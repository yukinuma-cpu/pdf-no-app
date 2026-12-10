mod engine;
mod similarity;

use engine::{Bitmap, Engine, Event, Result, bitmap_path, worker};
use serde::Serialize;
use std::{
    env, fs,
    io::{self, BufRead, BufReader, Write},
    path::{Path, PathBuf},
    process::{Command, Stdio},
    thread,
    time::{Duration, Instant, SystemTime, UNIX_EPOCH},
};

const DEADLINE: Duration = Duration::from_secs(15);
const USAGE: &str =
    "usage: p01bench INPUT_DIR [--out OUTPUT_DIR] [--max-pages 20] [--save-worst N]";

struct Options {
    input: PathBuf,
    out: PathBuf,
    cap: usize,
    save: usize,
}

fn options(
    first: std::ffi::OsString,
    mut args: impl Iterator<Item = std::ffi::OsString>,
) -> Result<Options> {
    let mut options = Options {
        input: first.into(),
        out: Path::new(env!("CARGO_MANIFEST_DIR")).join("out"),
        cap: 20,
        save: 0,
    };
    while let Some(flag) = args.next() {
        let value = args.next().ok_or(USAGE)?;
        match flag.to_str() {
            Some("--out") => options.out = value.into(),
            Some("--max-pages") => options.cap = value.to_str().ok_or(USAGE)?.parse()?,
            Some("--save-worst") => options.save = value.to_str().ok_or(USAGE)?.parse()?,
            _ => return Err(USAGE.into()),
        }
    }
    if options.cap == 0 {
        return Err("--max-pages must be positive".into());
    }
    Ok(options)
}

fn discover(dir: &Path, files: &mut Vec<PathBuf>) -> io::Result<()> {
    for entry in fs::read_dir(dir)? {
        let entry = entry?;
        let kind = entry.file_type()?;
        let path = entry.path();
        if kind.is_dir() {
            discover(&path, files)?;
        } else if kind.is_file()
            && path
                .extension()
                .is_some_and(|ext| ext.eq_ignore_ascii_case("pdf"))
        {
            files.push(path);
        }
    }
    Ok(())
}

#[derive(Default)]
struct Trial {
    open_ms: Option<f64>,
    total: usize,
    pages: Vec<Page>,
    status: String,
    error: String,
}

struct Page {
    number: usize,
    ms: f64,
    bitmap: Option<Bitmap>,
    error: Option<String>,
}

fn run_trial(engine: Engine, file: &Path, spool: &Path, cap: usize) -> Result<Trial> {
    let start = Instant::now();
    let mut child = Command::new(env::current_exe()?)
        .arg("--worker")
        .arg(engine.name())
        .arg(file)
        .arg(spool)
        .arg(cap.to_string())
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(fs::File::create(
            spool.join(format!("{}.stderr", engine.name())),
        )?)
        .spawn()?;
    let (exit, timed_out) = loop {
        if let Some(exit) = child.try_wait()? {
            break (exit, false);
        }
        if start.elapsed() >= DEADLINE {
            if let Err(error) = child.kill() {
                if let Some(exit) = child.try_wait()? {
                    break (exit, false);
                }
                return Err(error.into());
            }
            break (child.wait()?, true);
        }
        thread::sleep(Duration::from_millis(5));
    };

    let mut trial = Trial::default();
    let journal = spool.join(engine.name());
    let mut done = false;
    if journal.exists() {
        for line in BufReader::new(fs::File::open(journal)?).lines() {
            let line = line?;
            match serde_json::from_str::<Event>(&line) {
                Ok(Event::Open { ms, total }) => {
                    trial.open_ms = Some(ms);
                    trial.total = total;
                }
                Ok(Event::Page {
                    number,
                    ms,
                    bitmap,
                    error,
                }) => {
                    trial.pages.push(Page {
                        number,
                        ms,
                        bitmap,
                        error,
                    });
                }
                Ok(Event::Failed {
                    open_ms,
                    status,
                    error,
                }) => {
                    trial.open_ms = trial.open_ms.or(open_ms);
                    trial.status = status;
                    trial.error = error;
                    done = true;
                }
                Ok(Event::Done) => done = true,
                Err(_) if timed_out || !exit.success() => break,
                Err(error) => return Err(error.into()),
            }
        }
    }
    if timed_out {
        trial.status = "timeout".into();
        trial.error = "15 s engine/file deadline exceeded".into();
    } else if !exit.success() || !done {
        trial.status = "worker_error".into();
        let stderr =
            fs::read_to_string(spool.join(format!("{}.stderr", engine.name()))).unwrap_or_default();
        trial.error = format!("worker {exit} {}", stderr.trim());
    } else if trial.status.is_empty() {
        if trial.total == 0 {
            trial.status = "open_error".into();
            trial.error = "document reports zero pages".into();
        } else {
            trial.status = "ok".into();
        }
    }
    Ok(trial)
}

#[derive(Serialize)]
struct Row<'a> {
    file: &'a str,
    page: Option<usize>,
    pdfium_pages: usize,
    hayro_pages: usize,
    pdfium_file_status: &'a str,
    hayro_file_status: &'a str,
    pdfium_file_error: &'a str,
    hayro_file_error: &'a str,
    pdfium_open_ms: Option<f64>,
    hayro_open_ms: Option<f64>,
    pdfium_status: &'a str,
    hayro_status: &'a str,
    pdfium_error: &'a str,
    hayro_error: &'a str,
    pdfium_render_ms: Option<f64>,
    hayro_render_ms: Option<f64>,
    pdfium_width: Option<u32>,
    pdfium_height: Option<u32>,
    pdfium_bytes: Option<usize>,
    hayro_width: Option<u32>,
    hayro_height: Option<u32>,
    hayro_bytes: Option<usize>,
    ssim: Option<f64>,
}

struct Outcome<'a> {
    status: &'a str,
    error: &'a str,
    ms: Option<f64>,
    bitmap: Option<Bitmap>,
}

fn outcome(trial: &Trial, number: Option<usize>) -> Outcome<'_> {
    if let Some(page) = number.and_then(|number| {
        trial
            .pages
            .get(number - 1)
            .filter(|page| page.number == number)
    }) {
        Outcome {
            status: if page.bitmap.is_some() { "ok" } else { "error" },
            error: page.error.as_deref().unwrap_or(""),
            ms: Some(page.ms),
            bitmap: page.bitmap,
        }
    } else {
        let (status, error) = if trial.status == "ok" {
            ("missing_page", "engine reported fewer pages")
        } else {
            (trial.status.as_str(), trial.error.as_str())
        };
        Outcome {
            status,
            error,
            ms: None,
            bitmap: None,
        }
    }
}

#[derive(Default)]
struct Stats {
    times: Vec<f64>,
    opens: Vec<f64>,
    files_ok: usize,
    files_timeout: usize,
    page_errors: usize,
    page_timeouts: usize,
}

impl Stats {
    fn file(&mut self, trial: &Trial) {
        if let Some(ms) = trial.open_ms.filter(|_| trial.total > 0) {
            self.opens.push(ms);
        }
        self.files_ok += usize::from(
            trial.status == "ok" && trial.pages.iter().all(|page| page.bitmap.is_some()),
        );
        self.files_timeout += usize::from(trial.status == "timeout");
    }

    fn page(&mut self, outcome: &Outcome<'_>) {
        match outcome.status {
            "ok" => self.times.extend(outcome.ms),
            "timeout" => self.page_timeouts += 1,
            _ => self.page_errors += 1,
        }
    }
}

struct Ranked {
    score: f64,
    file: String,
    page: usize,
    png: Option<PathBuf>,
}

struct Spool(PathBuf);

impl Drop for Spool {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

fn percentile(values: &mut [f64], fraction: f64) -> String {
    if values.is_empty() {
        return "—".into();
    }
    values.sort_by(f64::total_cmp);
    let rank = fraction * (values.len() - 1) as f64;
    let lower = values[rank.floor() as usize];
    let upper = values[rank.ceil() as usize];
    format!("{:.3}", lower + (upper - lower) * rank.fract())
}

#[derive(Default)]
struct Coverage {
    pages: usize,
    paired: usize,
    threshold: usize,
}

fn summary(
    options: &Options,
    files: usize,
    coverage: Coverage,
    stats: &mut [Stats; 2],
    worst: &[Ranked],
    failures: &[String],
) -> Result<()> {
    let Coverage {
        pages,
        paired,
        threshold,
    } = coverage;
    let cap = options.cap;
    let mut report = fs::File::create(options.out.join("summary.md"))?;
    writeln!(
        report,
        "# P01 desktop rendering\n\nFiles: {files}. Page rows: {pages} (cap {cap}/file, 150 dpi).\n"
    )?;
    writeln!(
        report,
        "| Engine | Successful files | File timeouts | Successful pages | Page errors | Page timeouts | Median render (ms) | p95 render (ms) | Median open (ms) | p95 open (ms) |\n|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|"
    )?;
    for (name, data) in ["PDFium", "hayro"].into_iter().zip(stats) {
        let success = data.times.len();
        let rate = if pages == 0 {
            "—".into()
        } else {
            format!("{:.2}%", success as f64 / pages as f64 * 100.0)
        };
        writeln!(
            report,
            "| {name} | {}/{files} | {} | {success}/{pages} ({rate}) | {} | {} | {} | {} | {} | {} |",
            data.files_ok,
            data.files_timeout,
            data.page_errors,
            data.page_timeouts,
            percentile(&mut data.times, 0.5),
            percentile(&mut data.times, 0.95),
            percentile(&mut data.opens, 0.5),
            percentile(&mut data.opens, 0.95)
        )?;
    }
    writeln!(
        report,
        "\nSSIM ≥ 0.98: {threshold}/{paired} paired pages ({pages} page rows overall).\n\n## Worst 20 paired pages\n\n| SSIM | Page | File | PNG |\n|---:|---:|---|---|"
    )?;
    for entry in worst.iter().take(20) {
        let link = entry.png.as_ref().map_or(String::new(), |path| {
            format!("[PNG]({})", path.to_string_lossy().replace('\\', "/"))
        });
        writeln!(
            report,
            "| {:.6} | {} | {} | {link} |",
            entry.score,
            entry.page,
            markdown(&entry.file)
        )?;
    }
    if !failures.is_empty() {
        writeln!(report, "\n## File and page failures\n")?;
        for failure in failures {
            writeln!(report, "- {}", markdown(failure))?;
        }
    }
    Ok(())
}

fn markdown(value: &str) -> String {
    value
        .replace('&', "&amp;")
        .replace('<', "&lt;")
        .replace('>', "&gt;")
        .replace('|', "&#124;")
        .replace('[', "&#91;")
        .replace(']', "&#93;")
        .replace(['\r', '\n'], " ")
}

fn bench(options: Options) -> Result<()> {
    let mut files = Vec::new();
    discover(&options.input, &mut files)?;
    files.sort_unstable();
    if files.is_empty() {
        return Err("input directory contains no PDFs".into());
    }
    if !env::var_os("PDFIUM_DLL").is_some_and(|dll| Path::new(&dll).is_file()) {
        return Err("set PDFIUM_DLL to the path of the PDFium 8125 DLL".into());
    }
    fs::create_dir_all(&options.out)?;
    let id = format!(
        "{}-{}",
        std::process::id(),
        SystemTime::now().duration_since(UNIX_EPOCH)?.as_nanos()
    );
    let png_dir = PathBuf::from(format!("worst-{id}"));
    if options.save > 0 {
        fs::create_dir(options.out.join(&png_dir))?;
    }
    let mut csv = csv::Writer::from_path(options.out.join("results.csv"))?;
    let mut stats = [Stats::default(), Stats::default()];
    let mut coverage = Coverage::default();
    let mut worst: Vec<Ranked> = Vec::new();
    let mut failures = Vec::new();
    for (index, file) in files.iter().enumerate() {
        let name = file.strip_prefix(&options.input)?.to_string_lossy();
        eprintln!("[{}/{}] {name}", index + 1, files.len());
        let spool_path = options.out.join(format!(".spool-{id}-{index}"));
        fs::create_dir(&spool_path)?;
        let spool = Spool(spool_path);
        let mut trials = Vec::with_capacity(2);
        for (engine, data) in [Engine::Pdfium, Engine::Hayro].into_iter().zip(&mut stats) {
            let trial = run_trial(engine, file, &spool.0, options.cap)?;
            data.file(&trial);
            if trial.status != "ok" {
                failures.push(format!(
                    "{name} — {} {}: {}",
                    engine.name(),
                    trial.status,
                    trial.error
                ));
            }
            for page in trial.pages.iter().filter(|page| page.error.is_some()) {
                failures.push(format!(
                    "{name} page {} — {}: {}",
                    page.number,
                    engine.name(),
                    page.error.as_deref().unwrap_or_default()
                ));
            }
            trials.push(trial);
        }
        let (a, b) = (&trials[0], &trials[1]);
        let count = a.total.max(b.total).min(options.cap);
        for slot in 1..=count.max(1) {
            let number = (count != 0).then_some(slot);
            let (left, right) = (outcome(a, number), outcome(b, number));
            if number.is_some() {
                coverage.pages += 1;
                stats[0].page(&left);
                stats[1].page(&right);
            }
            let score = if let (Some(page), Some(l), Some(r)) = (number, left.bitmap, right.bitmap)
            {
                let left = similarity::load(&bitmap_path(&spool.0, Engine::Pdfium, page), l)?;
                let right = similarity::load(&bitmap_path(&spool.0, Engine::Hayro, page), r)?;
                let score = similarity::compare(&left, &right);
                coverage.paired += 1;
                coverage.threshold += usize::from(score >= 0.98);
                let rank = worst.partition_point(|entry| entry.score <= score);
                if rank < options.save.max(20) {
                    let png = if rank < options.save {
                        let path = png_dir.join(format!("file-{}-page-{page}.png", index + 1));
                        similarity::save_pair(&options.out.join(&path), &left, &right)?;
                        Some(path)
                    } else {
                        None
                    };
                    worst.insert(
                        rank,
                        Ranked {
                            score,
                            file: name.to_string(),
                            page,
                            png,
                        },
                    );
                    if let Some(path) = worst
                        .get_mut(options.save)
                        .and_then(|entry| entry.png.take())
                    {
                        fs::remove_file(options.out.join(path))?;
                    }
                    worst.truncate(options.save.max(20));
                }
                Some(score)
            } else {
                None
            };
            csv.serialize(Row {
                file: &name,
                page: number,
                pdfium_pages: a.total,
                hayro_pages: b.total,
                pdfium_file_status: &a.status,
                hayro_file_status: &b.status,
                pdfium_file_error: &a.error,
                hayro_file_error: &b.error,
                pdfium_open_ms: a.open_ms,
                hayro_open_ms: b.open_ms,
                pdfium_status: left.status,
                hayro_status: right.status,
                pdfium_error: left.error,
                hayro_error: right.error,
                pdfium_render_ms: left.ms,
                hayro_render_ms: right.ms,
                pdfium_width: left.bitmap.map(|b| b.width),
                pdfium_height: left.bitmap.map(|b| b.height),
                pdfium_bytes: left.bitmap.map(|b| b.bytes),
                hayro_width: right.bitmap.map(|b| b.width),
                hayro_height: right.bitmap.map(|b| b.height),
                hayro_bytes: right.bitmap.map(|b| b.bytes),
                ssim: score,
            })?;
        }
        csv.flush()?;
    }
    summary(
        &options,
        files.len(),
        coverage,
        &mut stats,
        &worst,
        &failures,
    )?;
    Ok(())
}

fn run() -> Result<()> {
    let mut args = env::args_os().skip(1);
    let first = args.next().ok_or(USAGE)?;
    if first == "--help" || first == "-h" {
        println!("{USAGE}");
        return Ok(());
    }
    if first == "--worker" {
        let engine = match args.next().as_deref().and_then(std::ffi::OsStr::to_str) {
            Some("pdfium") => Engine::Pdfium,
            Some("hayro") => Engine::Hayro,
            _ => return Err("invalid worker engine".into()),
        };
        let input = PathBuf::from(args.next().ok_or(USAGE)?);
        let spool = PathBuf::from(args.next().ok_or(USAGE)?);
        let cap = args
            .next()
            .and_then(|value| value.into_string().ok())
            .ok_or(USAGE)?
            .parse()?;
        return thread::spawn(move || {
            worker(engine, &input, &spool, cap).map_err(|error| error.to_string())
        })
        .join()
        .map_err(|payload| engine::panic_message(&*payload))?
        .map_err(Into::into);
    }
    bench(options(first, args)?)
}

fn main() -> std::process::ExitCode {
    match run() {
        Ok(()) => std::process::ExitCode::SUCCESS,
        Err(error) => {
            eprintln!("p01bench: {error}");
            std::process::ExitCode::FAILURE
        }
    }
}
