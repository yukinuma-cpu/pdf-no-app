# P02 results

Windows x64 desktop proxy measurements. Host CPU is an 11th Gen Intel Core i7-1165G7 at 2.80 GHz with 8 logical processors. Windows reports version 26H2, build 26300. Rust is 1.96.0 (ac68faa20 2026-05-25), host `x86_64-pc-windows-msvc`.

| Direct dependency | Cargo.lock version |
|---|---:|
| lopdf | 0.48.0 |
| pdf_oxide | 0.3.78 |
| hayro | 0.10.0 |
| hayro-syntax | 0.10.0 |
| getrandom | 0.4.4 |

Both editing crates use `default-features = false`. The AES-256 fixture uses lopdf's V5 handler (revision 6), with an OS-generated file key. qpdf was unavailable on PATH.

Each generated case runs once on a fresh editor. Merge uses two documents of the stated size, so the 1,000-page case verifies 2,000 output pages. The verifier is outside the timed phases. It checks both parsers' page counts, renders page 1 in hayro, checks for the fixture image in that raster, and inspects every page's text marker, image reference, MediaBox, CropBox and Rotate. Split verifies both output PDFs. Peak memory was skipped because the process also holds fixture and verifier state, and there is no per-operation peak sampling.

Corpus success requires load, full save and matching page counts in both verification parsers. Worker limits include process startup. The corpus check measures round-trip robustness without evaluating visual or document-feature fidelity.

## Recorded run

The benchmark used the unoptimized dev profile with debug information disabled. An initial parallel release build hit Windows' paging-file limit (OS error 1455). These timings are single desktop samples and leave optimized performance and the mobile target unresolved.

From this directory, with the fetched crates in the local Cargo cache:

```powershell
$env:CARGO_HOME = "$PWD/.cargo-home"
$env:CARGO_PROFILE_DEV_DEBUG = "0"
cargo test --locked --offline -j 1
cargo run --locked --offline -j 1
```

## Generated inputs

Each cell gives status and load / operation / save in milliseconds. Extract and split include save in operation time.

| Operation | lopdf 10 | pdf_oxide 10 | lopdf 1,000 | pdf_oxide 1,000 |
|---|---:|---:|---:|---:|
| Save | pass (1.707 / 0.000 / 0.411) | pass (22.798 / 0.000 / 9.722) | pass (148.424 / 0.000 / 52.737) | pass (14.148 / 0.000 / 559.346) |
| Delete | pass (1.270 / 0.368 / 0.564) | pass (1.036 / 0.018 / 14.972) | pass (171.114 / 55.875 / 49.075) | pass (12.521 / 0.056 / 590.759) |
| Rotate | pass (1.480 / 0.010 / 0.590) | pass (0.860 / 4.869 / 2.405) | pass (209.062 / 0.292 / 58.551) | pass (18.247 / 206.575 / 359.613) |
| Reorder | pass (1.227 / 0.275 / 0.326) | pass (0.857 / 0.042 / 8.879) | pass (135.880 / 36.363 / 41.827) | pass (15.324 / 0.604 / 536.529) |
| Extract | pass (0.807 / 0.299 / 0.000) | fail (0.834 / 10.578 / 0.000) | pass (64.728 / 14.097 / 0.000) | fail (2.853 / 507.923 / 0.000) |
| Split | pass (0.692 / 0.735 / 0.000) | fail (0.626 / 11.064 / 0.000) | pass (65.977 / 102.019 / 0.000) | fail (3.228 / 460.949 / 0.000) |
| Blank | pass (1.722 / 0.315 / 0.334) | unsupported (0.960 / 0.139 / 0.000) | pass (121.426 / 34.754 / 42.167) | unsupported (15.787 / 0.002 / 0.000) |
| Crop | pass (1.990 / 0.017 / 0.647) | pass (0.830 / 0.008 / 6.267) | pass (117.273 / 0.031 / 43.411) | pass (18.998 / 0.039 / 756.245) |
| Merge | pass (1.637 / 2.787 / 0.562) | fail (0.898 / 2.986 / 6.285) | pass (114.031 / 208.370 / 72.424) | fail (25.857 / 2698.936 / 784.553) |
| Incremental | pass (1.652 / 0.016 / 2.189) | unsupported (0.817 / 4.110 / 0.002) | pass (156.634 / 0.034 / 203.185) | unsupported (23.982 / 338.021 / 0.002) |
| Encrypt | pass (1.621 / 0.000 / 290.881) | fail (0.725 / 0.000 / 342.128) | pass (139.089 / 0.000 / 509.058) | fail (22.654 / 0.000 / 1085.809) |
| OpenEncrypted | pass (919.097 / 0.000 / 0.556) | pass (194.429 / 0.000 / 5.605) | pass (634.703 / 0.000 / 44.468) | pass (213.505 / 0.000 / 761.822) |

## Read-only corpus round trips

| Corpus | Library | Success | Failure | Caught panic | Timeout | Abnormal exit |
|---|---|---:|---:|---:|---:|---:|
| lopdf | lopdf | 6 | 0 | 0 | 0 | 0 |
| lopdf | pdf_oxide | 5 | 1 | 0 | 0 | 0 |
| hayro/tests | lopdf | 371 | 86 | 0 | 0 | 0 |
| hayro/tests | pdf_oxide | 361 | 95 | 0 | 0 | 1 |

## Findings

- **lopdf** passed all 24 generated cases. The 1,000 + 1,000 page merge took 394.825 ms including load and save. Both password roles could reopen its AES-256 output. The incremental output retained the complete input byte prefix and reopened with the edited rotation.
- **pdf_oxide** passed 12 generated cases. Extraction and split lost the expected first-page image pixels when the image resources were inherited. Merge produced a page with no effective MediaBox. The importer removes the source page's Parent entry before copying dependencies, so inherited entries need separate handling. Its AES-256 output opened in hayro with the user password, while lopdf rejected both the user and owner passwords. It successfully opened the lopdf-generated AES-256 input.
- **API limits** account for four unsupported pdf_oxide cases. The editor lacks a blank-page insertion method and rejects incremental saves through `save_to_bytes_with_options`. Its file-based incremental API is outside this comparison. The adapter also guards against reordering and ordered extraction after an in-memory merge, where the native API does not support the same index and ordering contract.
- The corpus had **zero caught panics and zero timeouts**. The pdf_oxide worker for `deeply_nested_object.pdf` aborted on a stack overflow. For the same file, lopdf retained its page and hayro-syntax reported zero pages when verifying the saved output. Other failures included unreadable cross-references, nested object-stream rejection and page-count mismatches. The minimal pdf_oxide configuration rejected lopdf's `assets/encrypted.pdf` because revision 4 requires its disabled `legacy-crypto` feature.

## Recommendation

Use lopdf as the primary structure-editing candidate for the next prototype. It covered all requested generated operations, preserved the tested page inheritance and destination outline, and passed 377 of 463 corpus round trips. Keep pdf_oxide as a comparison candidate for separate feature work. Its inheritance failures, AES-256 interoperability issue and worker crash affect this round's adoption decision.

**UNVERIFIED** — optimized build timing, on-device Android/iOS performance and the five-second mobile target, peak memory, PDFium compatibility, qpdf validation, and preservation of arbitrary forms, cross-page links and annotations.

`cargo test --locked --offline -j 1` passed 4 tests. `cargo run --locked --offline -j 1` exited successfully after printing all 48 generated cases and four corpus rows. `cargo fmt --check` and `cargo clippy --locked --offline -j 1 --all-targets -- -D warnings` passed. Clippy used the default dev profile.

## Claude によるレビューと結論（2026-12-09）
- コード確認: 非テストコードの `unwrap()` 0、lab 外への変更なし。依存は crates.io のみ（Cargo.lock 固定）。
- lopdf は生成ケース 24/24 合格（継承属性・追記保存・AES-256 往復を含む）、コーパス往復 377/463。pdf_oxide は継承リソースの扱い・結合・AES-256 相互運用で失敗があり、ワーカーのスタックオーバーフローも 1 件。
- **結論（ADR-0004）: 構造編集は lopdf を採用**。pdf_oxide はフォーム・墨消しの個別評価候補として保留。qpdf は未評価（破損修復・線形化のフォールバック候補として後続）。
- 未検証: 最適化ビルドでの速度、モバイル実機、PDFium（pdfrx）での出力表示互換。→ P02 の出力を P01 ベンチ（PDFium）で開く確認を次回に追加する。
