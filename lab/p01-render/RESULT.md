# P01 desktop results

Measurements on 2026-12-09 (JST). These are **Windows x64 desktop proxy
measurements**. Android/iOS rendering, mobile build compatibility, ABI size
impact, and peak memory were outside this run.

| Item | Value |
|---|---|
| CPU | Intel Core i7-1165G7 @ 2.80 GHz, 8 logical processors |
| OS | Windows x64, version 26H2, build 26300 |
| Rust | rustc 1.96.0 (ac68faa20, 2026-05-25), x86_64-pc-windows-msvc, LLVM 22.1.2 |
| PDFium DLL | chromium/8125 (158.0.8125.0) |
| PDFium archive SHA-256 (verified) | `9a964261760cff52570aabf038ab346d3a5034dd8b30d0d5fe8861235d356b8b` |
| Renderer versions from Cargo.lock | pdfium-render 0.9.8, hayro 0.10.0, hayro-syntax 0.10.0, hayro-interpret 0.10.0, vello_cpu 0.4.0 |
| Image codecs from Cargo.lock | hayro-jbig2 0.5.0, hayro-jpeg2000 0.6.0, image 0.25.10 |
| Generator versions from Cargo.lock | lopdf 0.48.0, krilla 0.8.2 |
| Report dependencies from Cargo.lock | csv 1.4.0, serde 1.0.229, serde_json 1.0.157 |

The external input trees were hayro `bcb55ec00888fca2041090ab6b7d7c0bba914e06`
(`tests/`), pdfrx `a3c2ac71511f96c799420dc1b5e47944fdc8c4c1`, and lopdf
`b3acd079ccfbf744c00b3df19661b40ed6bb403d`. The synthetic Japanese fixture
used the OFL-licensed Noto Sans JP in printpdf
`8b3d5058fd9fc596e4b1aa1bc068b733c0865e27`. See [README.md](README.md) for
the fixture and license details.

## Results at 150 dpi, at most 20 pages per file

| Corpus | Files | Engine | Successful files | Successful pages | Render median / p95 (ms) | Open median / p95 (ms) |
|---|---:|---|---:|---:|---:|---:|
| Synthetic | 7 | PDFium | 6/7 | 25/25 (100%) | 2.865 / 68.687 | 1.334 / 5.787 |
| Synthetic | 7 | hayro | 6/7 | 25/25 (100%) | 3.311 / 27.954 | 0.592 / 5.962 |
| hayro tests | 457 | PDFium | 370/457 | 528/550 (96.00%) | 13.708 / 160.039 | 2.942 / 35.224 |
| hayro tests | 457 | hayro | 383/457 | 544/550 (98.91%) | 17.901 / 84.329 | 0.662 / 20.646 |
| pdfrx | 5 | PDFium | 4/5 | 26/26 (100%) | 7.772 / 20.126 | 21.614 / 55.770 |
| pdfrx | 5 | hayro | 4/5 | 26/26 (100%) | 15.351 / 37.341 | 3.690 / 9.439 |
| lopdf | 6 | PDFium | 6/6 | 25/25 (100%) | 47.651 / 92.105 | 54.474 / 3052.534 |
| lopdf | 6 | hayro | 6/6 | 25/25 (100%) | 42.751 / 70.407 | 3.358 / 44.485 |

| Corpus | Paired renders / page rows | SSIM ≥ 0.98 / paired renders | Lowest SSIM | Generated report |
|---|---:|---:|---|---|
| Synthetic | 25/25 | 25/25 (100%) | 0.984567, `pages-200.pdf` p14 | [Summary](out/synthetic/summary.md) |
| hayro tests | 524/550 | 225/524 (42.94%) | 0.061701, `pdfs/custom/stream_jpx_indexed_bpc.pdf` p1 | [Summary](out/hayro/summary.md) |
| pdfrx | 26/26 | 24/26 (92.31%) | 0.965621, `hello.pdf` p2 | [Summary](out/pdfrx/summary.md) |
| lopdf | 25/25 | 23/25 (92.00%) | 0.944217, `assets/encrypted.pdf` p1 | [Summary](out/lopdf/summary.md) |

The synthetic corpus reached the P01 similarity threshold of 95% of paired
pages. Each external corpus fell below it. In the hayro test set, hayro
returned more page bitmaps while 299 of the 524 paired pages scored below 0.98.
Other low-scoring pages included `pdfs/load/shading_pattern_color_space.pdf`
p1 (0.202478) and `pdfs/custom/devicen_none.pdf` p1 (0.223953).
The benchmarks produced zero file timeouts, zero caught panics and zero
unexpected worker exits. Timing is from one run in fixed PDFium-first order
with ordinary filesystem caching. The lopdf PDFium open p95 is based on six
successful opens, including 3729.787 ms for `assets/AnnotationDemo.pdf`.

## Notable failures

- Synthetic `truncated.pdf` failed to open with PDFium
  `PdfiumLibraryInternalError(FormatError)` and hayro `Invalid`.
  Both engines rendered `encrypted.pdf` with the supplied fixture password and
  `japanese.pdf` with SSIM 0.993151. Both reported 200 pages in
  `pages-200.pdf` and rendered the first 20.
- pdfrx `packages/pdfrx_engine/test/assets/encrypted.pdf` failed to open
  without a password. PDFium returned `PdfiumLibraryInternalError(PasswordError)`
  and hayro returned `Decryption(PasswordProtected)`.
- hayro `pdfs/load/issue1051.pdf` is one of 56 fixtures that failed in both
  engines with PDFium `PdfiumLibraryInternalError(FormatError)` and hayro
  `Invalid`. `pdfs/custom/owner_password_aes_128.pdf` is one of nine with
  PDFium `PdfiumLibraryInternalError(PasswordError)` and hayro
  `Decryption(PasswordProtected)`.
- hayro `pdfs/custom/encrypted_cf_identity_ignored.pdf`,
  `encrypted_no_stmf.pdf`, and `encrypted_no_strf.pdf` rendered in hayro and
  returned PDFium `PdfiumLibraryInternalError(PasswordError)`.
  `pdfs/custom/encrypted_unknown_cfm.pdf` rendered in PDFium and returned
  hayro `Invalid`. `pdfs/load/encrypted_oob_length.pdf` rendered in PDFium
  and returned hayro `Decryption(InvalidEncryption)`.
- PDFium returned `PdfiumLibraryInternalError(Unknown)` for
  `pdfs/load/deeply_nested_page_tree.pdf` p1, `issue83.pdf` p4,
  `page_tree_cycle.pdf` p2, and `page_tree_cycle_with_siblings.pdf` pp1–2.
  Hayro reported three pages for `issue83.pdf` and one for
  `page_tree_cycle.pdf`. Its CSV message for the remaining page in each
  case is `engine reported fewer pages`.

## Reproduction

Run from the repository root. Cargo's registry cache was kept under the lab's
ignored output directory. The offline build followed an initial dependency
fetch.

```powershell
Set-Location lab/p01-render
$env:CARGO_HOME = Join-Path (Get-Location) 'out/cargo-home'
cargo fmt -p p01bench -p gencorpus
cargo build --release --locked --offline

$oss = (Resolve-Path '../../../pdf-no-app-oss').Path
$env:PDFIUM_DLL = Join-Path $oss 'bin/pdfium-8125/bin/pdfium.dll'
$font = Join-Path $oss 'printpdf/examples/assets/fonts/NotoSansJP-Regular.otf'
./target/release/gencorpus.exe out/corpus-gen $font

$env:P01_PDF_PASSWORD = 'p01-test'
./target/release/p01bench.exe out/corpus-gen --out out/synthetic --save-worst 5
Remove-Item Env:P01_PDF_PASSWORD
./target/release/p01bench.exe "$oss/pdfrx" --out out/pdfrx --save-worst 5
./target/release/p01bench.exe "$oss/lopdf" --out out/lopdf --save-worst 5
./target/release/p01bench.exe "$oss/hayro/tests" --out out/hayro --save-worst 5 2> out/hayro-progress.log
```

## Verification and limits

```powershell
cargo fmt -p p01bench -p gencorpus -- --check
cargo test --release --workspace --locked --offline
cargo clippy --release --workspace --all-targets --locked --offline -- -D warnings
./target/release/p01bench.exe out/corpus-gen --max-pages 1
```

Formatting passed, the SSIM unit test passed, and Clippy passed for both lab
packages. The local pdfium-render dependency emitted three upstream dead-code
warnings. The final command used the default output location and an empty
password, confirming the one-page cap and the encrypted fixture's expected
rejection. CSV totals and 20 side-by-side PNG signatures and dimensions were
checked.

The runs did not trigger the timeout, panic, or native worker exit paths, and
those paths were not tested with fault injection. Japanese coverage is
horizontal text. Flutter/pdfrx integration, vertical Japanese layout, and
mobile measurements remain unverified. Cargo metadata was inspected for
declared dependency licenses. The full cargo-deny license check was
unverified because cargo-deny was unavailable.

## Claude によるレビューと結論（2026-12-09）

- コード（`src/*.rs` 計約 900 行）を確認。非テストコードの `unwrap()` 0。pdfium-render は当初リポジトリ外のローカルパス依存だったため、同一コミットの git 依存に変更し、再ビルドと合成コーパスのスモーク実行（6/6 ページ、SSIM≥0.98）で同等動作を確認した。
- **PDFium を正解とみなした SSIM は「互換性」の近似にすぎない**。hayro テストコーパスはエッジケース集であり、PDFium 側が誤っているページも含みうる。低 SSIM ページは差分PNGの目視確認が別途必要（未実施）。
- それでも一般的な PDF（pdfrx / lopdf 同梱）で SSIM≥0.98 が 92% と合格基準（95%）未満で、JPX・DeviceN・シェーディングで大差が出た。**hayro は現時点で主描画エンジンとして PDFium と同等とは言えない**。
- 速度はデスクトップで同オーダー（hayro は p95 が短い、オープンが速い）。hayro は「純 Rust・unsafe 少・バイナリ配布不要」の利点があるため、サムネイル・保存後検証・デスクトップ版での補助エンジン候補として継続評価する。
- 結論（暫定、ADR-0003）: **主描画は PDFium**。所有方式は A 案（pdfrx）を初期採用候補とし、P03 の CI ビルド結果と P04 で確定する。
