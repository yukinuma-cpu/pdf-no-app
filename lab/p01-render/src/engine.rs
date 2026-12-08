use hayro::{
    PixmapSettings, RenderCache, RenderSettings, hayro_interpret::InterpreterSettings,
    hayro_syntax::Pdf, vello_cpu::color::palette::css::WHITE,
};
use pdfium_render::prelude::*;
use serde::{Deserialize, Serialize};
use std::{
    any::Any,
    env,
    fs::{self, File},
    io::{BufWriter, Write},
    panic::{AssertUnwindSafe, catch_unwind},
    path::Path,
    time::Instant,
};

pub const DPI_SCALE: f32 = 150.0 / 72.0;
pub type Result<T> = std::result::Result<T, Box<dyn std::error::Error>>;

#[derive(Clone, Copy)]
pub enum Engine {
    Pdfium,
    Hayro,
}

impl Engine {
    pub fn name(self) -> &'static str {
        match self {
            Self::Pdfium => "pdfium",
            Self::Hayro => "hayro",
        }
    }
}

#[derive(Deserialize, Serialize)]
pub enum Event {
    Open {
        ms: f64,
        total: usize,
    },
    Page {
        number: usize,
        ms: f64,
        bitmap: Option<Bitmap>,
        error: Option<String>,
    },
    Failed {
        open_ms: Option<f64>,
        status: String,
        error: String,
    },
    Done,
}

#[derive(Clone, Copy, Deserialize, Serialize)]
pub struct Bitmap {
    pub width: u32,
    pub height: u32,
    pub bytes: usize,
}

pub fn ms(start: Instant) -> f64 {
    start.elapsed().as_secs_f64() * 1000.0
}

pub fn panic_message(payload: &(dyn Any + Send)) -> String {
    payload
        .downcast_ref::<String>()
        .map(String::as_str)
        .or_else(|| payload.downcast_ref::<&str>().copied())
        .unwrap_or("non-string panic payload")
        .to_owned()
}

pub fn bitmap_path(dir: &Path, engine: Engine, page: usize) -> std::path::PathBuf {
    dir.join(format!("{}-{page}.rgba", engine.name()))
}

struct Trial<'a> {
    dir: &'a Path,
    engine: Engine,
    events: BufWriter<File>,
    cap: usize,
    open_started: Option<Instant>,
    opened: bool,
}

impl Trial<'_> {
    fn record(&mut self, event: Event) -> Result<()> {
        serde_json::to_writer(&mut self.events, &event)?;
        self.events.write_all(b"\n")?;
        self.events.flush()?;
        Ok(())
    }

    fn document(
        &mut self,
        total: usize,
        mut render: impl FnMut(usize) -> Result<(u32, u32, Vec<u8>)>,
    ) -> Result<()> {
        let open_ms = self.open_started.take().map(ms).unwrap_or_default();
        self.record(Event::Open { ms: open_ms, total })?;
        self.opened = true;
        for index in 0..total.min(self.cap) {
            let number = index + 1;
            let start = Instant::now();
            let result = catch_unwind(AssertUnwindSafe(|| render(index)));
            let elapsed = ms(start);
            let (bitmap, error) = match result {
                Ok(Ok((width, height, rgba))) => {
                    let bytes = rgba.len();
                    fs::write(bitmap_path(self.dir, self.engine, number), rgba)?;
                    (
                        Some(Bitmap {
                            width,
                            height,
                            bytes,
                        }),
                        None,
                    )
                }
                Ok(Err(error)) => (None, Some(error.to_string())),
                Err(payload) => {
                    self.record(Event::Page {
                        number,
                        ms: elapsed,
                        bitmap: None,
                        error: Some(format!("panic: {}", panic_message(&*payload))),
                    })?;
                    return Err("remaining pages skipped after renderer panic".into());
                }
            };
            self.record(Event::Page {
                number,
                ms: elapsed,
                bitmap,
                error,
            })?;
        }
        Ok(())
    }
}

fn check_dimensions(width: f32, height: f32) -> Result<()> {
    if width < 1.0
        || height < 1.0
        || !width.is_finite()
        || !height.is_finite()
        || width >= 65536.0
        || height >= 65536.0
        || width * height > 32_000_000.0
    {
        return Err(format!(
            "unsupported bitmap dimensions at 150 dpi: {width}x{height} (32 MP limit)"
        )
        .into());
    }
    Ok(())
}

fn pdfium(trial: &mut Trial<'_>, path: &Path, password: Option<&str>) -> Result<()> {
    let dll = env::var_os("PDFIUM_DLL").ok_or("PDFIUM_DLL is required")?;
    let pdfium = Pdfium::new(Pdfium::bind_to_library(dll)?);
    trial.open_started = Some(Instant::now());
    let pdf = pdfium.load_pdf_from_byte_vec(fs::read(path)?, password)?;
    let config = PdfRenderConfig::new().scale_page_by_factor(DPI_SCALE);
    trial.document(pdf.pages().len().try_into()?, |index| {
        let page = pdf.pages().get(index.try_into()?)?;
        check_dimensions(
            page.width().value * DPI_SCALE,
            page.height().value * DPI_SCALE,
        )?;
        let bitmap = page.render_with_config(&config)?;
        Ok((
            bitmap.width().try_into()?,
            bitmap.height().try_into()?,
            bitmap.as_rgba_bytes(),
        ))
    })
}

fn hayro(trial: &mut Trial<'_>, path: &Path, password: Option<&str>) -> Result<()> {
    trial.open_started = Some(Instant::now());
    let data = fs::read(path)?;
    let pdf = match password {
        Some(password) => Pdf::new_with_password(data, password),
        None => Pdf::new(data),
    }
    .map_err(|error| format!("{error:?}"))?;
    let cache = RenderCache::new();
    let interpreter = InterpreterSettings::default();
    let render = RenderSettings::default();
    let pixmap = PixmapSettings {
        x_scale: DPI_SCALE,
        y_scale: DPI_SCALE,
        bg_color: WHITE,
    };
    trial.document(pdf.pages().len(), |index| {
        let page = &pdf.pages()[index];
        let (width, height) = page.render_dimensions();
        check_dimensions(width * DPI_SCALE, height * DPI_SCALE)?;
        let bitmap = hayro::render(page, &cache, &interpreter, &render, &pixmap);
        Ok((
            bitmap.width().into(),
            bitmap.height().into(),
            bitmap.data_as_u8_slice().to_vec(),
        ))
    })
}

pub fn worker(engine: Engine, input: &Path, dir: &Path, cap: usize) -> Result<()> {
    let mut trial = Trial {
        dir,
        engine,
        events: BufWriter::new(File::create(dir.join(engine.name()))?),
        cap,
        open_started: None,
        opened: false,
    };
    let password = env::var("P01_PDF_PASSWORD").ok();
    let result = catch_unwind(AssertUnwindSafe(|| match engine {
        Engine::Pdfium => pdfium(&mut trial, input, password.as_deref()),
        Engine::Hayro => hayro(&mut trial, input, password.as_deref()),
    }));
    let error = match result {
        Ok(Ok(())) => return trial.record(Event::Done),
        Ok(Err(error)) => error.to_string(),
        Err(payload) => format!("panic: {}", panic_message(&*payload)),
    };
    let open_ms = trial.open_started.map(ms);
    trial.record(Event::Failed {
        open_ms,
        status: if trial.opened { "error" } else { "open_error" }.into(),
        error,
    })
}
