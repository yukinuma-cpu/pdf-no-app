use image_pdf::{Fit, ImageInput, Orientation, PageSize};

#[flutter_rust_bridge::frb(opaque)]
pub struct ImagePdfSession {
    builder: Option<image_pdf::ImagePdfBuilder>,
}

impl ImagePdfSession {
    pub fn add_image(&mut self, bytes: Vec<u8>, quarter_turns: u8) -> Result<(), String> {
        self.builder
            .as_mut()
            .ok_or("PDF作成は終了しました。")?
            .add_image(ImageInput {
                bytes,
                quarter_turns,
            })
    }

    pub fn finish(&mut self) -> Result<Vec<u8>, String> {
        self.builder
            .take()
            .ok_or("PDF作成は終了しました。")?
            .finish()
    }
}

pub fn begin_image_pdf(
    page_size: String,
    orientation: String,
    margin_pt: f32,
    fit: String,
) -> Result<ImagePdfSession, String> {
    let size = match page_size.as_str() {
        "fit" => PageSize::Fit,
        "a4" => PageSize::A4,
        "letter" => PageSize::Letter,
        _ => return Err("用紙サイズが不正です。".into()),
    };
    let orientation = match orientation.as_str() {
        "auto" => Orientation::Auto,
        "portrait" => Orientation::Portrait,
        "landscape" => Orientation::Landscape,
        _ => return Err("用紙の向きが不正です。".into()),
    };
    let fit = match fit.as_str() {
        "contain" => Fit::Contain,
        "cover" => Fit::Cover,
        _ => return Err("画像の配置方法が不正です。".into()),
    };
    Ok(ImagePdfSession {
        builder: Some(image_pdf::ImagePdfBuilder::new(
            size,
            orientation,
            margin_pt,
            fit,
        )?),
    })
}
