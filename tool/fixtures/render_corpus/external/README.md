# External Render Corpus Fixtures (Real Word / Excel / Google Docs Exports)

This directory holds **committed, synthetic external PDFs** exported from real
proprietary/cloud producers (Microsoft Word, Microsoft Excel, Google Docs,
Google Sheets, Apple Pages, Acrobat, etc.) that cannot be run headless on
Ubuntu CI runners.

## Rules (Mandatory — `docs/LICENSE_POLICY.md` & `AGENTS.md`)
1. **Project-authored synthetic content only.** Never commit real user PDFs,
   personal data, screenshots of private documents, or copyrighted third-party
   text/images.
2. **Keep files compact** (`< 300 KiB` each when feasible).
3. **Document producer, version, and font facts** in the table below AND
   register the file in `registry.json` (see schema below) so `render_refs.py`
   automatically renders Poppler + MuPDF references and includes it in
   `manifest.json`.
4. **License safety**: use only system-bundled/standard fonts or OFL fonts
   where redistributing a subsetted PDF is permitted. Do not embed
   redistribution-restricted fonts.

## Registered External Fixtures

| File | Producer | App Version | OS | Scripts | Expected Font Facts | Notes |
|---|---|---|---|---|---|---|
| *(none committed yet)* | — | — | — | — | — | Add rows here when real Word / Excel / Google Docs exports are committed |

## Adding an External Fixture

1. Author a 1-page synthetic document in Word, Excel, or Google Docs with
   project-authored JA / EN / ZH / KO text (and tables/grids for spreadsheets).
2. Export to PDF and copy the PDF into `tool/fixtures/render_corpus/external/`
   using snake_case naming (e.g. `word_win_ja_en.pdf`, `excel_mac_grid.pdf`,
   `gdocs_cjk_table.pdf`).
3. Add a row to the table above stating exact **Producer**, **App Version**,
   and **OS** (check `pdfinfo` / `pdffonts` output).
4. Create or update `tool/fixtures/render_corpus/external/registry.json`:

```json
[
  {
    "id": "ext_word_win_ja_en",
    "file": "word_win_ja_en.pdf",
    "producer_label": "Microsoft Word 2410 (Windows 11)",
    "expects_cjk_fallback": false,
    "reference_tolerance": "embedded",
    "pages": [
      {
        "page_number": 1,
        "regions": []
      }
    ]
  }
]
```

5. Run the `render-corpus` workflow (or `render_refs.py` on Linux) to verify
   Poppler and MuPDF agree within tolerance and include the fixture in
   `manifest.json`.
