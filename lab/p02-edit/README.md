# P02 PDF page editing comparison

This standalone Rust workspace compares the in-memory editing APIs in lopdf and pdf_oxide. The results are Windows x64 desktop proxy measurements.

From this directory, run:

```powershell
cargo test --locked
cargo run --locked
cargo clippy --locked --all-targets -- -D warnings
```

Use `cargo run --locked --release` to measure an optimized build. The recorded profile and commands are in [RESULT.md](RESULT.md).

The bench generates its inputs in memory. Keep the upstream checkouts at `../pdf-no-app-oss/lopdf` and `../pdf-no-app-oss/hayro`, relative to the **repository root**. The bench walks the lopdf checkout and the hayro checkout's `tests` directory recursively. Each library/file pair runs in a separate worker with a 15-second deadline. The worker reads the input and saves only to memory. It distinguishes errors, caught panics, timeouts and other abnormal worker exits.

Each generated case prints its status and elapsed load, operation and save times in milliseconds. Extract and split include serialization in operation time because the adapter returns bytes directly. The verifier reparses each generated output with lopdf and hayro-syntax, renders the first page with hayro and checks page order, geometry and image resources. The corpus run checks page counts through both parsers without rasterizing every PDF. See [RESULT.md](RESULT.md) for the recorded run.

## Adapter contract

- Page indices are zero-based. Reorder takes a full permutation. Extraction keeps the requested order. Rotation is relative and clockwise in multiples of 90 degrees. Box coordinates are PDF user-space points.
- lopdf flattens the tree for structural operations and copies inheritable entries onto retained pages before reparenting. Extraction and import are page-level operations. They copy page dependencies and omit the source catalog's outlines, form tree and name trees. Destination catalog entries survive a merge. The PoC does not reconcile links, bookmarks or form fields that target a removed page.
- Incremental output retains the original revision and appends changed objects. lopdf limits this mode to unencrypted inputs. Opening with a password then calling ordinary save is an unencrypted export with lopdf. Use the explicit AES-256 API to produce encrypted bytes.
