//! Dart へ公開する Rust API（flutter_rust_bridge）。
//!
//! ここは薄いアダプター層。ロジックは `pdfapp_core`（../../core）に置く。

use std::io::Write;
use std::path::PathBuf;

use flutter_rust_bridge::frb;

#[frb(init)]
pub fn init_app() {
    flutter_rust_bridge::setup_default_user_utils();
}

/// コアのバージョン情報（FFI 往復確認用）。
#[frb(sync)]
pub fn core_info() -> String {
    format!(
        "pdfapp_core {} / target {}",
        env!("CARGO_PKG_VERSION"),
        std::env::consts::ARCH
    )
}

/// 転送スループット計測用: width*height の RGBA テストパターンを返す（P03）。
pub fn render_test_pattern(width: u32, height: u32, seed: u8) -> Vec<u8> {
    let mut out = vec![0u8; (width as usize) * (height as usize) * 4];
    for (i, px) in out.chunks_exact_mut(4).enumerate() {
        let x = (i as u32) % width.max(1);
        let y = (i as u32) / width.max(1);
        px[0] = (x as u8).wrapping_add(seed);
        px[1] = (y as u8).wrapping_add(seed);
        px[2] = ((x ^ y) as u8).wrapping_add(seed);
        px[3] = 255;
    }
    out
}

/// 原本保護付きの安全な書き込み（pdfapp_core::storage）。
pub fn safe_write_file(path: String, bytes: Vec<u8>) -> Result<(), String> {
    let target = PathBuf::from(path);
    pdfapp_core::storage::atomic_save(
        &target,
        |f| f.write_all(&bytes),
        |p| {
            let len = std::fs::metadata(p).map_err(|e| e.to_string())?.len();
            if len as usize == bytes.len() {
                Ok(())
            } else {
                Err(format!("size mismatch: {len} != {}", bytes.len()))
            }
        },
    )
    .map_err(|e| e.to_string())
}

/// 起動時のクラッシュ復元（中断した保存の残骸を整理）。
pub fn recover_interrupted_save(path: String) -> Result<String, String> {
    pdfapp_core::storage::recover(&PathBuf::from(path))
        .map(|r| format!("{r:?}"))
        .map_err(|e| e.to_string())
}

/// PDF の右綴じ指定を返す。指定がない場合や読めない場合は None。
pub fn pdf_reading_direction(path: String) -> Result<Option<String>, String> {
    Ok(engine_lopdf::pdf_reading_direction(&PathBuf::from(path)).map(str::to_owned))
}
