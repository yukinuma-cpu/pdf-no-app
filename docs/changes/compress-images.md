## OSS
| R15 | image 0.25.10 | `JpegEncoder` | `pdf_optimize` の通常依存（既定機能を無効化、`jpeg` のみ） | MIT OR Apache-2.0 | 純 Rust | 画像の非可逆圧縮 | オフラインキャッシュの配布物を確認。代替候補の `jpeg-encoder` はキャッシュになし |
| R16 | zune-jpeg 0.5.15 / zune-core 0.5.4 | `JpegDecoder`、寸法制限と出力色空間 | `pdf_optimize` の通常依存 | MIT OR Apache-2.0 OR Zlib | 純 Rust | ヘッダー検査付き JPEG デコード | オフラインキャッシュの配布物を確認 |
