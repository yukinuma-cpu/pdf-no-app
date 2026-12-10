# P01 — PDF rendering comparison

This standalone Rust workspace compares PDFium and hayro at 150 dpi. The first
20 pages of each PDF are measured by default. The desktop benchmark supports
the P01 rendering decision and has no dependency on the application workspace.

## Build and run on Windows x64

From the repository root:

```powershell
Set-Location lab/p01-render
$oss = (Resolve-Path '../../../pdf-no-app-oss').Path
$env:PDFIUM_DLL = Join-Path $oss 'bin/pdfium-8125/bin/pdfium.dll'
$font = Join-Path $oss 'printpdf/examples/assets/fonts/NotoSansJP-Regular.otf'

cargo build --release --locked
./target/release/gencorpus.exe out/corpus-gen $font

$env:P01_PDF_PASSWORD = 'p01-test'
./target/release/p01bench.exe out/corpus-gen --out out/synthetic --save-worst 5
Remove-Item Env:P01_PDF_PASSWORD

./target/release/p01bench.exe "$oss/hayro/tests" --out out/hayro --save-worst 5
./target/release/p01bench.exe "$oss/pdfrx" --out out/pdfrx --save-worst 5
./target/release/p01bench.exe "$oss/lopdf" --out out/lopdf --save-worst 5
```

- `PDFIUM_DLL` is required and points to the Chromium 8125 build.
- `P01_PDF_PASSWORD` is optional and applies to every file in the invocation.
  The synthetic encrypted PDF uses the public fixture password `p01-test`.
- `--max-pages N` sets a positive cap. `--out DIR` defaults to this workspace's
  `out/`. The input directory is searched recursively for case-insensitive
  `.pdf` extensions. External corpora are opened read-only.
- `--save-worst N` saves the N lowest-scoring paired pages to a run-specific
  directory. PNGs have PDFium on the left and hayro on the right at native
  bitmap sizes. The worst-20 table links to saved images where available.

The generator creates Helvetica text, overlapping vector shapes with alpha and
Multiply blending, a 2000 × 2000 pt page, a 200-page PDF, a truncated PDF,
and a password-protected PDF. A second positional argument adds a horizontal
Japanese text fixture with an embedded font subset. Use a fresh output folder
when changing the fixture set.

## Measurement

Each engine/file trial runs sequentially in its own child process on a worker
thread, with a 15 s wall-clock deadline including child startup, input reads,
and bitmap spooling. The controller kills a timed-out child and preserves
already recorded pages. Rust panics are caught and recorded. A native abort
surfaces as a child exit. The lab rejects rasters above 32 MP or outside
hayro's 16-bit dimension range.

Open time includes reading and parsing the file. Render time includes page
lookup, rendering, and conversion to RGBA. Disk writes, SSIM, and PNG encoding
are outside those render timings. Output size is the raw RGBA byte count.
Results include a file-only row when neither engine can establish a page count.
Page success uses the union of the capped page ranges. File success requires a
successful open and every scheduled page for that engine to complete. Timing
percentiles use linear interpolation and successful samples only.

Both engines render on white. SSIM uses grayscale pixels in non-overlapping
8 × 8 windows with partial edge windows, equally weighted. When bitmap
dimensions differ, hayro grayscale is resized to the PDFium dimensions using
triangle filtering. The CSV preserves the original dimensions. The similarity
rate is over paired renders and is reported alongside total page coverage.

## Dependency and fixture provenance

- `pdfium-render` 0.9.8 (MIT OR Apache-2.0) is a git dependency pinned to
  commit `96a0c474791952cfcdef922936e49da8ef4119e9` (crates.io offered releases
  through 0.9.7 at the time; Claude switched the original local path dependency
  to this pinned git rev on 2026-12-09 for reproducibility). The selected binding
  features are `pdfium_8125`, `thread_safe`, and `image_025`. The DLL is external.
- Registry `hayro` (MIT OR Apache-2.0) uses its default font/CMap features.
  Registry `lopdf` (MIT) and `krilla` (MIT OR Apache-2.0) generate the
  fixtures. The lockfile pins registry versions.
- Noto Sans JP Regular 1.004 was read from the local printpdf checkout's
  `examples/assets/fonts/`. Copyright © 2014, 2015 Adobe Systems Incorporated.
  The accompanying `OFL.txt` identifies SIL OFL 1.1. The font SHA-256 is
  `5d0df56f107605387e0de494b22dfc7fb05d8d79ffd981474e7be11dbe571882`.
- Generated PDFs, external PDFs and PNGs, and the PDFium DLL are outside
  the tracked workspace contents. Keep the source notices with any later
  redistribution of applicable assets.

See [RESULT.md](RESULT.md) for the measured runs.
