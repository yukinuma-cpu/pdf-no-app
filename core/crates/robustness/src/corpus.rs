//! Deterministic corpus of broken and hostile PDFs.
//!
//! Every case is generated from code in this file: a handful of valid seed PDFs
//! (text and outline, annotations, AcroForm, image, object streams, encryption,
//! incremental update), mechanical mutations of each seed (truncation, byte
//! flips, deleted and duplicated runs), and hand-written structural attacks
//! (reference cycles, deep nesting, impossible sizes, broken cross-reference
//! data, decompression bombs). The same build always yields the same bytes.

use std::fmt::Write as _;
use std::io::Write as _;

/// One input PDF (possibly not a PDF at all).
pub struct Case {
    /// Stable name used in failure messages, e.g. `annots/flip-12`.
    pub name: String,
    pub bytes: Vec<u8>,
}

impl Case {
    fn new(name: impl Into<String>, bytes: Vec<u8>) -> Self {
        Self {
            name: name.into(),
            bytes,
        }
    }
}

/// Valid seed documents that the mutations start from.
pub fn seeds() -> Vec<Case> {
    let basic = basic();
    let annots = annotations();
    let form = acro_form();
    let mut seeds = vec![
        Case::new("basic", basic.clone()),
        Case::new("annots", annots.clone()),
        Case::new("form", form.clone()),
        Case::new("image", image()),
        Case::new("incremental", incremental(&basic)),
    ];
    for (name, source) in [
        ("objstm-basic", &basic),
        ("objstm-annots", &annots),
        ("objstm-form", &form),
    ] {
        if let Ok(bytes) = object_streams(source) {
            seeds.push(Case::new(name, bytes));
        }
    }
    if let Ok(bytes) = encrypted(&basic) {
        seeds.push(Case::new("encrypted", bytes));
    }
    seeds
}

/// Mechanical mutations of one seed.
pub fn mutations(seed: &Case) -> Vec<Case> {
    let bytes = &seed.bytes;
    let len = bytes.len();
    let mut cases = Vec::new();
    let mut rng = Lcg::new(fnv1a(seed.name.as_bytes()));

    // Truncation at evenly spaced points and at the structural markers.
    for step in 1..=24 {
        let at = len * step / 25;
        cases.push(Case::new(
            format!("{}/truncate-{at}", seed.name),
            bytes[..at].to_vec(),
        ));
    }
    for marker in [&b"xref"[..], b"trailer", b"startxref", b"%%EOF", b"stream"] {
        if let Some(at) = rfind(bytes, marker) {
            for cut in [at, at + marker.len() / 2, at + marker.len()] {
                let cut = cut.min(len);
                cases.push(Case::new(
                    format!(
                        "{}/truncate-at-{}-{cut}",
                        seed.name,
                        String::from_utf8_lossy(marker)
                    ),
                    bytes[..cut].to_vec(),
                ));
            }
        }
    }

    // Random byte flips, from one byte up to eight.
    for index in 0..48 {
        let mut mutated = bytes.clone();
        let flips = 1 + rng.below(8);
        for _ in 0..flips {
            let at = rng.below(len);
            mutated[at] ^= 1 << rng.below(8);
        }
        cases.push(Case::new(format!("{}/flip-{index}", seed.name), mutated));
    }

    // Replace digits with other digits: offsets, lengths, counts and references.
    let digits: Vec<usize> = (0..len).filter(|&i| bytes[i].is_ascii_digit()).collect();
    if !digits.is_empty() {
        for index in 0..24 {
            let mut mutated = bytes.clone();
            for _ in 0..1 + rng.below(3) {
                let at = digits[rng.below(digits.len())];
                mutated[at] = b"0123456789"[rng.below(10)];
            }
            cases.push(Case::new(format!("{}/digit-{index}", seed.name), mutated));
        }
    }

    // Delete and duplicate short runs.
    for index in 0..12 {
        let at = rng.below(len);
        let run = (1 + rng.below(64)).min(len - at);
        let mut deleted = bytes.clone();
        deleted.drain(at..at + run);
        cases.push(Case::new(format!("{}/delete-{index}", seed.name), deleted));

        let mut duplicated = bytes.clone();
        let copy = bytes[at..at + run].to_vec();
        duplicated.splice(at..at, copy);
        cases.push(Case::new(
            format!("{}/duplicate-{index}", seed.name),
            duplicated,
        ));
    }
    cases
}

/// Hand-written structural attacks and degenerate inputs.
pub fn handcrafted() -> Vec<Case> {
    let mut cases = vec![
        Case::new("empty", Vec::new()),
        Case::new("whitespace", b" \r\n\t \n".to_vec()),
        Case::new("header-only", b"%PDF-1.7\n".to_vec()),
        Case::new("header-eof", b"%PDF-1.7\n%%EOF\n".to_vec()),
        Case::new("not-pdf-png", b"\x89PNG\r\n\x1a\n\0\0\0\rIHDR".to_vec()),
        Case::new("nul-bytes", vec![0; 4096]),
        Case::new("garbage", Lcg::new(7).bytes(8192)),
        Case::new(
            "header-garbage",
            [b"%PDF-1.7\n".as_slice(), &Lcg::new(11).bytes(8192)].concat(),
        ),
        Case::new(
            "unknown-version",
            replace_once(&basic(), b"%PDF-1.7", b"%PDF-9.9"),
        ),
        Case::new(
            "leading-garbage",
            [Lcg::new(13).bytes(1024), basic()].concat(),
        ),
        Case::new(
            "trailing-garbage",
            [basic(), Lcg::new(17).bytes(1024)].concat(),
        ),
    ];

    cases.extend(cross_reference_cases());
    cases.extend(catalog_and_page_tree_cases());
    cases.extend(nesting_cases());
    cases.extend(stream_cases());
    cases.extend(object_stream_cases());
    cases.extend(encryption_cases());
    cases.extend(page_attribute_cases());
    cases.extend(annotation_cases());
    cases.extend(form_cases());
    cases.extend(navigation_cases());
    cases.extend(size_cases());
    cases
}

/// Every case: seeds, their mutations and the hand-written ones.
pub fn all() -> Vec<Case> {
    let seeds = seeds();
    let mut cases: Vec<Case> = seeds.iter().flat_map(mutations).collect();
    cases.extend(handcrafted());
    cases.extend(seeds);
    cases
}

// ---------------------------------------------------------------------------
// Seed documents

const FONT: &str =
    "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>";

fn basic_objects() -> Vec<(u32, Vec<u8>)> {
    vec![
        (
            1,
            obj(
                "<< /Type /Catalog /Pages 2 0 R /Outlines 8 0 R /PageMode /UseOutlines \
                 /PageLabels << /Nums [0 << /S /r >> 1 << /S /D /St 5 >>] >> \
                 /ViewerPreferences << /Direction /R2L >> >>",
            ),
        ),
        (
            2,
            obj(
                "<< /Type /Pages /Kids [3 0 R 5 0 R] /Count 2 /MediaBox [0 0 612 792] \
                 /Resources << /Font << /F1 7 0 R >> >> >>",
            ),
        ),
        (3, obj("<< /Type /Page /Parent 2 0 R /Contents 4 0 R >>")),
        (
            4,
            stream("", b"BT /F1 24 Tf 72 700 Td (Hello page 1) Tj ET"),
        ),
        (
            5,
            obj("<< /Type /Page /Parent 2 0 R /Contents 6 0 R /Rotate 90 \
                 /CropBox [10 10 600 780] >>"),
        ),
        (
            6,
            stream(
                "",
                b"BT /F1 18 Tf 72 600 Td (Second page) Tj ET 0 0 1 rg 100 100 200 150 re f",
            ),
        ),
        (7, obj(FONT)),
        (
            8,
            obj("<< /Type /Outlines /First 9 0 R /Last 9 0 R /Count 1 >>"),
        ),
        (
            9,
            obj("<< /Title (Page 2) /Parent 8 0 R /Dest [5 0 R /Fit] >>"),
        ),
    ]
}

/// Two text pages with an outline, page labels and right-to-left reading.
pub fn basic() -> Vec<u8> {
    build(&basic_objects(), "")
}

fn annotation_objects() -> Vec<(u32, Vec<u8>)> {
    vec![
        (1, obj("<< /Type /Catalog /Pages 2 0 R >>")),
        (2, obj("<< /Type /Pages /Kids [3 0 R] /Count 1 >>")),
        (
            3,
            obj(
                "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] /Contents 4 0 R \
                 /Resources << /Font << /F1 13 0 R >> >> \
                 /Annots [5 0 R 7 0 R 8 0 R 9 0 R 10 0 R 11 0 R 12 0 R] >>",
            ),
        ),
        (4, stream("", b"BT /F1 12 Tf 72 700 Td (Annotated) Tj ET")),
        (
            5,
            obj(
                "<< /Type /Annot /Subtype /Square /Rect [100 100 200 200] /C [1 0 0] \
                 /IC [0 1 0] /BS << /W 2 >> /NM (sq1) /P 3 0 R /AP << /N 6 0 R >> >>",
            ),
        ),
        (
            6,
            stream(
                "/Type /XObject /Subtype /Form /BBox [0 0 100 100]",
                b"1 0 0 RG 2 w 1 1 98 98 re S",
            ),
        ),
        (
            7,
            obj(
                "<< /Type /Annot /Subtype /Ink /Rect [50 300 250 400] /C [0 0 1] \
                 /InkList [[60 310 100 350 150 390] [70 320 240 330]] /BS << /W 3 >> >>",
            ),
        ),
        (
            8,
            obj(
                "<< /Type /Annot /Subtype /FreeText /Rect [300 500 500 560] \
                 /Contents (Hello) /DA (/Helv 12 Tf 0 g) >>",
            ),
        ),
        (
            9,
            obj(
                "<< /Type /Annot /Subtype /Highlight /Rect [72 690 300 720] /C [1 1 0] \
                 /QuadPoints [72 720 300 720 72 690 300 690] >>",
            ),
        ),
        (
            10,
            obj(
                "<< /Type /Annot /Subtype /Text /Rect [400 700 420 720] /Contents (note) \
                 /Name /Comment /Popup 11 0 R >>",
            ),
        ),
        (
            11,
            obj("<< /Type /Annot /Subtype /Popup /Rect [420 600 560 700] /Parent 10 0 R >>"),
        ),
        (
            12,
            obj("<< /Type /Annot /Subtype /Link /Rect [72 50 200 70] \
                 /A << /S /URI /URI (https://example.com/) >> >>"),
        ),
        (13, obj(FONT)),
    ]
}

/// One page carrying markup, ink, free text, note, popup and link annotations.
pub fn annotations() -> Vec<u8> {
    build(&annotation_objects(), "")
}

fn form_objects() -> Vec<(u32, Vec<u8>)> {
    vec![
        (
            1,
            obj(
                "<< /Type /Catalog /Pages 2 0 R /AcroForm << /Fields [5 0 R 6 0 R 7 0 R 10 0 R] \
                 /DA (/Helv 0 Tf 0 g) /DR << /Font << /Helv 11 0 R >> >> >> >>",
            ),
        ),
        (2, obj("<< /Type /Pages /Kids [3 0 R] /Count 1 >>")),
        (
            3,
            obj(
                "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] /Contents 4 0 R \
                 /Annots [5 0 R 6 0 R 8 0 R 9 0 R 10 0 R] >>",
            ),
        ),
        (4, stream("", b"0 g 72 760 m 520 760 l S")),
        (
            5,
            obj(
                "<< /Type /Annot /Subtype /Widget /FT /Tx /T (name) /V (Taro) \
                 /Rect [100 700 300 720] /P 3 0 R /DA (/Helv 12 Tf 0 g) /F 4 >>",
            ),
        ),
        (
            6,
            obj(
                "<< /Type /Annot /Subtype /Widget /FT /Btn /T (agree) /V /Off /AS /Off \
                 /Rect [100 660 120 680] /P 3 0 R /F 4 /MK << /CA (4) >> \
                 /AP << /N << /Yes 12 0 R /Off 14 0 R >> >> >>",
            ),
        ),
        (
            7,
            obj("<< /FT /Btn /Ff 49152 /T (choice) /V /A /Kids [8 0 R 9 0 R] >>"),
        ),
        (
            8,
            obj(
                "<< /Type /Annot /Subtype /Widget /Parent 7 0 R /Rect [100 620 120 640] \
                 /P 3 0 R /AS /A /AP << /N << /A 12 0 R /Off 14 0 R >> >> >>",
            ),
        ),
        (
            9,
            obj(
                "<< /Type /Annot /Subtype /Widget /Parent 7 0 R /Rect [140 620 160 640] \
                 /P 3 0 R /AS /Off /AP << /N << /B 12 0 R /Off 14 0 R >> >> >>",
            ),
        ),
        (
            10,
            obj(
                "<< /Type /Annot /Subtype /Widget /FT /Ch /Ff 131072 /T (city) \
                 /Opt [(Tokyo) (Osaka) [(nagoya) (Nagoya)]] /V (Osaka) \
                 /Rect [100 560 300 580] /P 3 0 R /DA (/Helv 10 Tf 0 g) >>",
            ),
        ),
        (11, obj(FONT)),
        (
            12,
            stream(
                "/Type /XObject /Subtype /Form /BBox [0 0 20 20]",
                b"0 g 4 4 12 12 re f",
            ),
        ),
        // Object 13 is intentionally absent: the xref marks it free.
        (
            14,
            stream("/Type /XObject /Subtype /Form /BBox [0 0 20 20]", b""),
        ),
    ]
}

/// A form with text, checkbox, radio group and combo box fields.
pub fn acro_form() -> Vec<u8> {
    build(&form_objects(), "")
}

fn image_objects(image: Vec<u8>) -> Vec<(u32, Vec<u8>)> {
    vec![
        (1, obj("<< /Type /Catalog /Pages 2 0 R >>")),
        (
            2,
            obj("<< /Type /Pages /Kids [3 0 R] /Count 1 /MediaBox [0 0 595 842] >>"),
        ),
        (
            3,
            obj("<< /Type /Page /Parent 2 0 R /Contents 4 0 R \
                 /Resources << /XObject << /Im1 5 0 R >> >> >>"),
        ),
        (4, stream("", b"q 400 0 0 300 100 300 cm /Im1 Do Q")),
        (5, image),
    ]
}

/// A page drawing a Flate-compressed RGB image (the compression path).
pub fn image() -> Vec<u8> {
    let mut pixels = Vec::with_capacity(64 * 64 * 3);
    for y in 0..64u8 {
        for x in 0..64u8 {
            pixels.extend_from_slice(&[x * 4, y * 4, x.wrapping_mul(y)]);
        }
    }
    build(
        &image_objects(stream(
            "/Type /XObject /Subtype /Image /Width 64 /Height 64 /ColorSpace /DeviceRGB \
             /BitsPerComponent 8 /Filter /FlateDecode",
            &deflate(&pixels),
        )),
        "",
    )
}

/// `basic` plus an incremental update that replaces the first page's content.
fn incremental(basic: &[u8]) -> Vec<u8> {
    let previous_xref = xref_offset(basic);
    let mut out = basic.to_vec();
    let object_offset = out.len();
    out.extend_from_slice(&stream("", b"BT /F1 30 Tf 72 650 Td (Updated) Tj ET"));
    // `stream` yields only the body; wrap it as object 10.
    let body = out.split_off(object_offset);
    let object_offset = out.len();
    out.extend_from_slice(b"10 0 obj\n");
    out.extend_from_slice(&body);
    out.extend_from_slice(b"\nendobj\n");
    let page_offset = out.len();
    out.extend_from_slice(b"3 0 obj\n<< /Type /Page /Parent 2 0 R /Contents 10 0 R >>\nendobj\n");
    let xref = out.len();
    let mut tail = String::new();
    let _ = write!(
        tail,
        "xref\n0 1\n0000000000 65535 f\r\n3 1\n{page_offset:010} 00000 n\r\n\
         10 1\n{object_offset:010} 00000 n\r\n\
         trailer\n<< /Size 11 /Root 1 0 R /Prev {previous_xref} >>\nstartxref\n{xref}\n%%EOF\n"
    );
    out.extend_from_slice(tail.as_bytes());
    out
}

fn object_streams(source: &[u8]) -> Result<Vec<u8>, pdf_optimize::Error> {
    let options = pdf_optimize::Options {
        use_object_streams: true,
        ..pdf_optimize::Options::default()
    };
    pdf_optimize::optimize(source, options).map(|(bytes, _)| bytes)
}

fn encrypted(source: &[u8]) -> Result<Vec<u8>, pdfapp_core::editor::EditError> {
    use engine_lopdf::password_protection::{encrypt_pdf, PdfPermissions};
    let permissions = PdfPermissions {
        print: true,
        copy: true,
        modify: true,
        annotate: true,
        fill_forms: true,
        extract_accessibility: true,
        assemble: true,
        print_high: true,
    };
    encrypt_pdf(source, "user".to_owned(), None, permissions)
}

// ---------------------------------------------------------------------------
// Hand-written cases

fn with_object(objects: &[(u32, Vec<u8>)], id: u32, body: Vec<u8>) -> Vec<(u32, Vec<u8>)> {
    let mut objects: Vec<_> = objects.iter().filter(|(n, _)| *n != id).cloned().collect();
    objects.push((id, body));
    objects.sort_by_key(|(n, _)| *n);
    objects
}

fn basic_with(id: u32, body: &str) -> Vec<u8> {
    build(&with_object(&basic_objects(), id, obj(body)), "")
}

fn cross_reference_cases() -> Vec<Case> {
    let base = basic();
    let startxref = rfind(&base, b"startxref").unwrap_or(0);
    let head = &base[..startxref];
    let with_startxref = |value: &str| {
        let mut bytes = head.to_vec();
        bytes.extend_from_slice(format!("startxref\n{value}\n%%EOF\n").as_bytes());
        bytes
    };
    let xref_at = xref_offset(&base);
    let trailer_at = rfind(&base, b"trailer").unwrap_or(base.len());
    let shifted_entries = {
        let table = String::from_utf8_lossy(&base[xref_at..trailer_at]);
        let mut out = String::new();
        for line in table.lines() {
            if line.len() == 18 && line.ends_with(" n") {
                let offset: u64 = line[..10].parse().unwrap_or(0);
                let _ = writeln!(out, "{:010}{}", offset + 7, &line[10..]);
            } else {
                let _ = writeln!(out, "{line}");
            }
        }
        [&base[..xref_at], out.as_bytes(), &base[trailer_at..]].concat()
    };
    let without_trailer = [&base[..trailer_at], &base[startxref..]].concat();
    let without_xref = [&base[..xref_at], &base[trailer_at..]].concat();
    vec![
        Case::new("xref/startxref-out-of-range", with_startxref("99999999")),
        Case::new("xref/startxref-negative", with_startxref("-1")),
        Case::new(
            "xref/startxref-u64-max",
            with_startxref("18446744073709551615"),
        ),
        Case::new(
            "xref/startxref-overflow",
            with_startxref("99999999999999999999999999"),
        ),
        Case::new("xref/startxref-zero", with_startxref("0")),
        Case::new("xref/startxref-not-number", with_startxref("abc")),
        Case::new("xref/startxref-missing", head.to_vec()),
        Case::new("xref/no-eof-marker", base[..base.len() - 6].to_vec()),
        Case::new("xref/entries-shifted", shifted_entries),
        Case::new("xref/trailer-missing", without_trailer),
        Case::new("xref/table-missing", without_xref),
        Case::new(
            "xref/entry-out-of-bounds",
            replace_once(&base, b"n\r\n", b"n\r\n").splice_entry(4, "0099999999 00000 n"),
        ),
        Case::new(
            "xref/entry-generation-huge",
            base.clone().splice_entry(3, "0000000009 99999 n"),
        ),
        Case::new(
            "xref/subsection-count-huge",
            replace_once(&base, b"xref\n0 10\n", b"xref\n0 99999999\n"),
        ),
        Case::new(
            "xref/subsection-start-huge",
            replace_once(&base, b"xref\n0 10\n", b"xref\n4294967290 10\n"),
        ),
        Case::new(
            "xref/size-huge",
            replace_once(&base, b"/Size 10", b"/Size 2147483647"),
        ),
        Case::new(
            "xref/size-negative",
            replace_once(&base, b"/Size 10", b"/Size -10"),
        ),
        Case::new("xref/prev-self", prev_loop(&base, PrevLoop::SelfLoop)),
        Case::new("xref/prev-mutual", prev_loop(&base, PrevLoop::Mutual)),
        Case::new(
            "xref/prev-out-of-range",
            prev_loop(&base, PrevLoop::OutOfRange),
        ),
        Case::new("xref/long-update-chain", long_update_chain(&base, 300)),
    ]
}

enum PrevLoop {
    SelfLoop,
    Mutual,
    OutOfRange,
}

fn prev_loop(base: &[u8], kind: PrevLoop) -> Vec<u8> {
    let mut out = base.to_vec();
    let first = out.len();
    let page = "3 0 obj\n<< /Type /Page /Parent 2 0 R /Contents 4 0 R >>\nendobj\n";
    out.extend_from_slice(page.as_bytes());
    let xref_a = out.len();
    let prev_a = match kind {
        PrevLoop::SelfLoop => xref_a,
        PrevLoop::Mutual => xref_a + 200,
        PrevLoop::OutOfRange => 987_654_321,
    };
    let section = |prev: usize| {
        format!(
            "xref\n0 1\n0000000000 65535 f\r\n3 1\n{first:010} 00000 n\r\n\
             trailer\n<< /Size 10 /Root 1 0 R /Prev {prev} >>\n"
        )
    };
    let mut a = section(prev_a);
    if matches!(kind, PrevLoop::Mutual) {
        // Pad so the second section lands exactly at xref_a + 200.
        while a.len() < 200 {
            a.push(' ');
        }
        a.truncate(200);
        a.push_str(&section(xref_a));
        out.extend_from_slice(a.as_bytes());
        out.extend_from_slice(format!("startxref\n{}\n%%EOF\n", xref_a + 200).as_bytes());
    } else {
        out.extend_from_slice(a.as_bytes());
        out.extend_from_slice(format!("startxref\n{xref_a}\n%%EOF\n").as_bytes());
    }
    out
}

fn long_update_chain(base: &[u8], updates: usize) -> Vec<u8> {
    let mut out = base.to_vec();
    let mut prev = xref_offset(base);
    for index in 0..updates {
        let object = out.len();
        out.extend_from_slice(
            format!(
                "4 0 obj\n<< /Length 18 >>\nstream\nBT ({index:06}) Tj ET\nendstream\nendobj\n"
            )
            .as_bytes(),
        );
        let xref = out.len();
        out.extend_from_slice(
            format!(
                "xref\n0 1\n0000000000 65535 f\r\n4 1\n{object:010} 00000 n\r\n\
                 trailer\n<< /Size 10 /Root 1 0 R /Prev {prev} >>\n"
            )
            .as_bytes(),
        );
        prev = xref;
    }
    out.extend_from_slice(format!("startxref\n{prev}\n%%EOF\n").as_bytes());
    out
}

fn catalog_and_page_tree_cases() -> Vec<Case> {
    let page = "<< /Type /Page /Parent 2 0 R /Contents 4 0 R >>";
    vec![
        Case::new("root/missing", build(&basic_objects(), "").retrailer("")),
        Case::new(
            "root/points-to-stream",
            build(&basic_objects(), "").retrailer("/Root 4 0 R"),
        ),
        Case::new(
            "root/points-to-integer",
            basic_with(1, "42").to_vec(),
        ),
        Case::new(
            "root/dangling",
            build(&basic_objects(), "").retrailer("/Root 99 0 R"),
        ),
        Case::new(
            "root/object-zero",
            build(&basic_objects(), "").retrailer("/Root 0 0 R"),
        ),
        Case::new(
            "root/object-u32-max",
            build(&basic_objects(), "").retrailer("/Root 4294967295 65535 R"),
        ),
        Case::new(
            "root/object-overflow",
            build(&basic_objects(), "").retrailer("/Root 99999999999999999999 0 R"),
        ),
        Case::new(
            "root/pages-is-catalog",
            basic_with(1, "<< /Type /Catalog /Pages 1 0 R >>"),
        ),
        Case::new(
            "root/pages-missing",
            basic_with(1, "<< /Type /Catalog >>"),
        ),
        Case::new(
            "pages/kids-self",
            basic_with(2, "<< /Type /Pages /Kids [2 0 R] /Count 1 >>"),
        ),
        Case::new(
            "pages/kids-mutual",
            build(
                &with_object(
                    &with_object(
                        &basic_objects(),
                        2,
                        obj("<< /Type /Pages /Kids [3 0 R 10 0 R] /Count 3 /MediaBox [0 0 612 792] >>"),
                    ),
                    10,
                    obj("<< /Type /Pages /Parent 2 0 R /Kids [2 0 R 5 0 R] /Count 2 >>"),
                ),
                "",
            ),
        ),
        Case::new(
            "pages/page-listed-twice",
            basic_with(
                2,
                "<< /Type /Pages /Kids [3 0 R 3 0 R 3 0 R] /Count 3 /MediaBox [0 0 612 792] >>",
            ),
        ),
        Case::new(
            "pages/count-huge",
            basic_with(
                2,
                "<< /Type /Pages /Kids [3 0 R 5 0 R] /Count 2147483647 /MediaBox [0 0 612 792] >>",
            ),
        ),
        Case::new(
            "pages/count-negative",
            basic_with(
                2,
                "<< /Type /Pages /Kids [3 0 R 5 0 R] /Count -5 /MediaBox [0 0 612 792] >>",
            ),
        ),
        Case::new(
            "pages/count-not-number",
            basic_with(
                2,
                "<< /Type /Pages /Kids [3 0 R 5 0 R] /Count (two) /MediaBox [0 0 612 792] >>",
            ),
        ),
        Case::new(
            "pages/empty",
            basic_with(2, "<< /Type /Pages /Kids [] /Count 0 >>"),
        ),
        Case::new(
            "pages/kids-not-array",
            basic_with(2, "<< /Type /Pages /Kids 3 0 R /Count 1 /MediaBox [0 0 612 792] >>"),
        ),
        Case::new(
            "pages/kids-not-references",
            basic_with(
                2,
                "<< /Type /Pages /Kids [1 2 (three) /Four null] /Count 4 /MediaBox [0 0 612 792] >>",
            ),
        ),
        Case::new(
            "pages/kid-is-catalog",
            basic_with(2, "<< /Type /Pages /Kids [1 0 R] /Count 1 >>"),
        ),
        Case::new(
            "pages/kid-dangling",
            basic_with(2, "<< /Type /Pages /Kids [3 0 R 77 0 R] /Count 2 /MediaBox [0 0 612 792] >>"),
        ),
        Case::new(
            "pages/page-parent-self",
            basic_with(3, "<< /Type /Page /Parent 3 0 R /Contents 4 0 R >>"),
        ),
        Case::new(
            "pages/page-type-missing",
            basic_with(3, "<< /Parent 2 0 R /Contents 4 0 R >>"),
        ),
        Case::new(
            "pages/page-type-pages",
            basic_with(3, "<< /Type /Pages /Parent 2 0 R /Contents 4 0 R >>"),
        ),
        Case::new(
            "pages/inherited-reference-cycle",
            build(
                &with_object(
                    &with_object(
                        &basic_objects(),
                        2,
                        obj("<< /Type /Pages /Kids [3 0 R 5 0 R] /Count 2 /MediaBox 10 0 R \
                             /Resources 11 0 R /Rotate 12 0 R >>"),
                    ),
                    10,
                    obj("11 0 R"),
                )
                .into_iter()
                .chain([(11, obj("10 0 R")), (12, obj("12 0 R"))])
                .collect::<Vec<_>>(),
                "",
            ),
        ),
        Case::new("pages/deep-tree", deep_page_tree(3000)),
        Case::new("pages/unused-copy", basic_with(10, page)),
    ]
}

fn deep_page_tree(depth: u32) -> Vec<u8> {
    // 1: catalog, 2..2+depth: nested Pages nodes, then one leaf page and its content.
    let leaf = depth + 2;
    let mut objects = vec![(1, obj("<< /Type /Catalog /Pages 2 0 R >>"))];
    for id in 2..leaf {
        let parent = if id == 2 {
            String::new()
        } else {
            format!("/Parent {} 0 R", id - 1)
        };
        objects.push((
            id,
            obj(&format!(
                "<< /Type /Pages {parent} /Kids [{} 0 R] /Count 1 /MediaBox [0 0 200 200] >>",
                id + 1
            )),
        ));
    }
    objects.push((
        leaf,
        obj(&format!(
            "<< /Type /Page /Parent {} 0 R /Contents {} 0 R >>",
            leaf - 1,
            leaf + 1
        )),
    ));
    objects.push((leaf + 1, stream("", b"0 0 1 rg 10 10 50 50 re f")));
    build(&objects, "")
}

fn nesting_cases() -> Vec<Case> {
    let depth = 100_000;
    let arrays = format!("{}{}", "[".repeat(depth), "]".repeat(depth));
    let dicts = format!("{}{}", "<< /A ".repeat(depth), ">> ".repeat(depth));
    let unclosed = "[".repeat(depth);
    let chain_len = 20_000u32;
    let mut chain = basic_objects();
    // Page 3's /Contents resolves through a long chain of indirect references.
    chain.retain(|(id, _)| *id != 3);
    chain.push((3, obj("<< /Type /Page /Parent 2 0 R /Contents 100 0 R >>")));
    for id in 100..100 + chain_len {
        chain.push((id, obj(&format!("{} 0 R", id + 1))));
    }
    chain.push((
        100 + chain_len,
        stream("", b"BT /F1 24 Tf 72 700 Td (end of chain) Tj ET"),
    ));
    vec![
        Case::new(
            "nesting/arrays-in-page",
            basic_with(
                3,
                &format!("<< /Type /Page /Parent 2 0 R /Contents 4 0 R /Deep {arrays} >>"),
            ),
        ),
        Case::new(
            "nesting/dicts-in-page",
            basic_with(
                3,
                &format!("<< /Type /Page /Parent 2 0 R /Contents 4 0 R /Deep {dicts} >>"),
            ),
        ),
        Case::new(
            "nesting/arrays-in-trailer",
            build(&basic_objects(), &format!("/Deep {arrays}")),
        ),
        Case::new(
            "nesting/unclosed-array",
            basic_with(
                3,
                &format!("<< /Type /Page /Parent 2 0 R /Contents 4 0 R /Deep {unclosed}"),
            ),
        ),
        Case::new("nesting/arrays-as-object", basic_with(10, &arrays)),
        Case::new("nesting/reference-chain", build(&chain, "")),
        Case::new("nesting/reference-self", basic_with(3, "3 0 R")),
    ]
}

fn stream_cases() -> Vec<Case> {
    let content = |dict: &str, data: &[u8]| {
        let mut body = format!("<< {dict} >>\nstream\n").into_bytes();
        body.extend_from_slice(data);
        body.extend_from_slice(b"\nendstream");
        build(&with_object(&basic_objects(), 4, body), "")
    };
    let bomb = deflate(&vec![0u8; 64 * 1024 * 1024]);
    let mut cases = vec![
        Case::new(
            "stream/length-huge",
            content("/Length 999999999", b"BT ET"),
        ),
        Case::new("stream/length-negative", content("/Length -5", b"BT ET")),
        Case::new("stream/length-not-number", content("/Length (x)", b"BT ET")),
        Case::new("stream/length-missing", content("", b"BT ET")),
        Case::new("stream/length-self", content("/Length 4 0 R", b"BT ET")),
        Case::new("stream/length-dangling", content("/Length 88 0 R", b"BT ET")),
        Case::new(
            "stream/length-too-short",
            content("/Length 2", b"BT /F1 24 Tf (abc) Tj ET"),
        ),
        Case::new(
            "stream/no-endstream",
            basic_with(4, "<< /Length 5 >>\nstream\nBT ET"),
        ),
        Case::new(
            "stream/flate-garbage",
            content("/Length 64 /Filter /FlateDecode", &Lcg::new(23).bytes(64)),
        ),
        Case::new(
            "stream/flate-truncated",
            {
                let data = deflate(&[b'q'; 4096]);
                content(
                    &format!("/Length {} /Filter /FlateDecode", data.len() / 2),
                    &data[..data.len() / 2],
                )
            },
        ),
        Case::new(
            "stream/unknown-filters",
            content("/Length 5 /Filter [/Foo /Bar /FlateDecode]", b"BT ET"),
        ),
        Case::new(
            "stream/filter-chain-long",
            content(
                &format!("/Length 5 /Filter [{}]", "/ASCIIHexDecode ".repeat(5000)),
                b"BT ET",
            ),
        ),
        Case::new(
            "stream/bad-predictor",
            content(
                "/Length 5 /Filter /FlateDecode /DecodeParms << /Predictor 15 /Columns -1 /Colors 0 /BitsPerComponent 99 >>",
                b"BT ET",
            ),
        ),
        Case::new(
            "stream/columns-huge",
            {
                let data = deflate(&[0u8; 512]);
                content(
                    &format!(
                        "/Length {} /Filter /FlateDecode /DecodeParms << /Predictor 12 /Columns 2147483647 >>",
                        data.len()
                    ),
                    &data,
                )
            },
        ),
        Case::new(
            "stream/contents-bomb",
            content(
                &format!("/Length {} /Filter /FlateDecode", bomb.len()),
                &bomb,
            ),
        ),
        Case::new(
            "stream/contents-array-cycle",
            build(
                &with_object(
                    &basic_objects(),
                    3,
                    obj("<< /Type /Page /Parent 2 0 R /Contents 10 0 R >>"),
                )
                .into_iter()
                .chain([(10, obj("[4 0 R 10 0 R]"))])
                .collect::<Vec<_>>(),
                "",
            ),
        ),
        Case::new(
            "stream/contents-not-stream",
            basic_with(3, "<< /Type /Page /Parent 2 0 R /Contents 7 0 R >>"),
        ),
    ];
    // Images that the compressor would decode.
    let image_case = |name: &str, image: Vec<u8>| Case::new(name, build(&image_objects(image), ""));
    cases.extend([
        image_case(
            "image/dimensions-huge",
            stream(
                "/Type /XObject /Subtype /Image /Width 1000000 /Height 1000000 \
                 /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /FlateDecode",
                &deflate(&[0x80; 300]),
            ),
        ),
        image_case(
            "image/dimensions-zero",
            stream(
                "/Type /XObject /Subtype /Image /Width 0 /Height 0 \
                 /ColorSpace /DeviceRGB /BitsPerComponent 8",
                b"",
            ),
        ),
        image_case(
            "image/dimensions-negative",
            stream(
                "/Type /XObject /Subtype /Image /Width -64 /Height 64 \
                 /ColorSpace /DeviceRGB /BitsPerComponent 8",
                &[0; 64],
            ),
        ),
        image_case(
            "image/bits-weird",
            stream(
                "/Type /XObject /Subtype /Image /Width 8 /Height 8 \
                 /ColorSpace /DeviceRGB /BitsPerComponent 3",
                &[0x55; 24],
            ),
        ),
        image_case(
            "image/data-short",
            stream(
                "/Type /XObject /Subtype /Image /Width 512 /Height 512 \
                 /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /FlateDecode",
                &deflate(&[0x10; 1000]),
            ),
        ),
        image_case(
            "image/dct-garbage",
            stream(
                "/Type /XObject /Subtype /Image /Width 64 /Height 64 \
                 /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /DCTDecode",
                &[&[0xFF, 0xD8, 0xFF, 0xC0][..], &Lcg::new(29).bytes(2048)].concat(),
            ),
        ),
        image_case(
            "image/dct-huge-header",
            stream(
                "/Type /XObject /Subtype /Image /Width 65535 /Height 65535 \
                 /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /DCTDecode",
                &[
                    0xFF, 0xD8, 0xFF, 0xC0, 0x00, 0x11, 0x08, 0xFF, 0xFF, 0xFF, 0xFF, 0x03, 0x01,
                    0x11, 0x00, 0x02, 0x11, 0x01, 0x03, 0x11, 0x01, 0xFF, 0xD9,
                ],
            ),
        ),
        image_case(
            "image/bomb",
            stream(
                &format!(
                    "/Type /XObject /Subtype /Image /Width 8192 /Height 8192 \
                     /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /FlateDecode /Length {}",
                    bomb.len()
                ),
                &bomb,
            ),
        ),
        image_case(
            "image/colorspace-cycle",
            stream(
                "/Type /XObject /Subtype /Image /Width 8 /Height 8 \
                 /ColorSpace [/Indexed [/Indexed /DeviceRGB 1 <000000FFFFFF>] 1 <0001>] \
                 /BitsPerComponent 8",
                &[0; 64],
            ),
        ),
        image_case(
            "image/smask-self",
            stream(
                "/Type /XObject /Subtype /Image /Width 8 /Height 8 \
                 /ColorSpace /DeviceGray /BitsPerComponent 8 /SMask 5 0 R",
                &[0; 64],
            ),
        ),
    ]);
    cases
}

fn object_stream_cases() -> Vec<Case> {
    let objstm = |dict: &str, data: &[u8]| {
        // Object 10 is an object stream; object 7 (the font) claims to live in it.
        let mut objects = basic_objects();
        objects.retain(|(id, _)| *id != 7);
        objects.push((10, stream(&format!("/Type /ObjStm {dict}"), data)));
        build_with_compressed(&objects, &[(7, 10, 0)])
    };
    vec![
        Case::new(
            "objstm/n-huge",
            objstm("/N 2147483647 /First 4", b"7 0 << /Type /Font >>"),
        ),
        Case::new(
            "objstm/first-out-of-range",
            objstm("/N 1 /First 99999", b"7 0 << /Type /Font >>"),
        ),
        Case::new(
            "objstm/first-negative",
            objstm("/N 1 /First -4", b"7 0 << /Type /Font >>"),
        ),
        Case::new(
            "objstm/header-garbage",
            objstm("/N 3 /First 6", b"x y z\n<< >>"),
        ),
        Case::new(
            "objstm/contains-itself",
            objstm("/N 1 /First 5", b"10 0 << /Type /ObjStm /N 1 /First 5 >>"),
        ),
        Case::new(
            "objstm/extends-cycle",
            objstm(
                "/N 1 /First 4 /Extends 10 0 R",
                b"7 0 << /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
            ),
        ),
        Case::new("objstm/index-out-of-range", {
            let mut objects = basic_objects();
            objects.retain(|(id, _)| *id != 7);
            objects.push((
                10,
                stream(
                    "/Type /ObjStm /N 1 /First 4",
                    b"7 0 << /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
                ),
            ));
            build_with_compressed(&objects, &[(7, 10, 4000)])
        }),
        Case::new("objstm/container-missing", {
            let mut objects = basic_objects();
            objects.retain(|(id, _)| *id != 7);
            build_with_compressed(&objects, &[(7, 55, 0)])
        }),
        Case::new("xrefstm/w-zero", xref_stream("/W [0 0 0]", None)),
        Case::new("xrefstm/w-huge", xref_stream("/W [255 255 255]", None)),
        Case::new("xrefstm/w-negative", xref_stream("/W [1 -2 1]", None)),
        Case::new("xrefstm/w-short", xref_stream("/W [1 2]", None)),
        Case::new(
            "xrefstm/index-huge",
            xref_stream("/W [1 4 2]", Some("[0 2147483647]")),
        ),
        Case::new(
            "xrefstm/index-odd",
            xref_stream("/W [1 4 2]", Some("[0 5 6]")),
        ),
    ]
}

fn encryption_cases() -> Vec<Case> {
    let base = basic_objects();
    let with_encrypt = |dict: &str| {
        let mut objects = base.clone();
        objects.push((10, obj(dict)));
        build(
            &objects,
            "/Encrypt 10 0 R /ID [<00112233445566778899AABBCCDDEEFF> <00112233445566778899AABBCCDDEEFF>]",
        )
    };
    let u = "<".to_owned() + &"00".repeat(32) + ">";
    vec![
        Case::new(
            "encrypt/unknown-filter",
            with_encrypt("<< /Filter /NotARealSecurityHandler /V 1 /R 2 >>"),
        ),
        Case::new(
            "encrypt/unknown-revision",
            with_encrypt(&format!("<< /Filter /Standard /V 99 /R 99 /O {u} /U {u} /P -1 >>")),
        ),
        Case::new(
            "encrypt/short-keys",
            with_encrypt("<< /Filter /Standard /V 2 /R 3 /Length 128 /O <00> /U <00> /P -1 >>"),
        ),
        Case::new(
            "encrypt/length-huge",
            with_encrypt(&format!(
                "<< /Filter /Standard /V 2 /R 3 /Length 2147483647 /O {u} /U {u} /P -1 >>"
            )),
        ),
        Case::new(
            "encrypt/aesv3-garbage",
            with_encrypt(&format!(
                "<< /Filter /Standard /V 5 /R 6 /Length 256 /O {u} /U {u} /OE {u} /UE {u} /Perms <00> /P -1 \
                 /CF << /StdCF << /CFM /AESV3 /Length 32 >> >> /StmF /StdCF /StrF /StdCF >>"
            )),
        ),
        Case::new(
            "encrypt/crypt-filter-cycle",
            with_encrypt(&format!(
                "<< /Filter /Standard /V 4 /R 4 /Length 128 /O {u} /U {u} /P -1 \
                 /CF 10 0 R /StmF /StdCF /StrF /StdCF >>"
            )),
        ),
        Case::new(
            "encrypt/dangling",
            build(&base, "/Encrypt 99 0 R"),
        ),
        Case::new(
            "encrypt/not-dictionary",
            build(&base, "/Encrypt 42"),
        ),
        Case::new(
            "encrypt/no-id",
            {
                let mut objects = base.clone();
                objects.push((
                    10,
                    obj(&format!("<< /Filter /Standard /V 2 /R 3 /Length 128 /O {u} /U {u} /P -1 >>")),
                ));
                build(&objects, "/Encrypt 10 0 R")
            },
        ),
    ]
}

fn page_attribute_cases() -> Vec<Case> {
    let page = |extra: &str| {
        basic_with(
            3,
            &format!("<< /Type /Page /Parent 2 0 R /Contents 4 0 R {extra} >>"),
        )
    };
    vec![
        Case::new("page/mediabox-zero", page("/MediaBox [0 0 0 0]")),
        Case::new("page/mediabox-inverted", page("/MediaBox [612 792 0 0]")),
        Case::new(
            "page/mediabox-huge",
            page("/MediaBox [0 0 1e308 99999999999999999999999999999999999999]"),
        ),
        Case::new(
            "page/mediabox-negative-huge",
            page("/MediaBox [-3.4e38 -3.4e38 3.4e38 3.4e38]"),
        ),
        Case::new("page/mediabox-short", page("/MediaBox [0 0]")),
        Case::new("page/mediabox-types", page("/MediaBox [/a (b) true null]")),
        Case::new("page/mediabox-not-array", page("/MediaBox 5")),
        Case::new(
            "page/cropbox-outside",
            page("/CropBox [5000 5000 6000 6000]"),
        ),
        Case::new("page/rotate-45", page("/Rotate 45")),
        Case::new("page/rotate-negative", page("/Rotate -270")),
        Case::new("page/rotate-i64-max", page("/Rotate 9223372036854775807")),
        Case::new("page/rotate-i64-min", page("/Rotate -9223372036854775808")),
        Case::new("page/rotate-real", page("/Rotate 90.5")),
        Case::new("page/rotate-string", page("/Rotate (ninety)")),
        Case::new("page/userunit-zero", page("/UserUnit 0")),
        Case::new("page/resources-not-dict", page("/Resources 5")),
        Case::new(
            "page/resources-self",
            build(
                &with_object(
                    &basic_objects(),
                    3,
                    obj("<< /Type /Page /Parent 2 0 R /Contents 4 0 R /Resources 10 0 R >>"),
                )
                .into_iter()
                .chain([(10, obj("<< /XObject << /X 10 0 R >> /Font 10 0 R >>"))])
                .collect::<Vec<_>>(),
                "",
            ),
        ),
        Case::new(
            "page/form-xobject-self",
            build(
                &with_object(
                    &basic_objects(),
                    3,
                    obj("<< /Type /Page /Parent 2 0 R /Contents 4 0 R \
                         /Resources << /XObject << /X 10 0 R >> >> >>"),
                )
                .into_iter()
                .chain([(
                    10,
                    stream(
                        "/Type /XObject /Subtype /Form /BBox [0 0 10 10] \
                         /Resources << /XObject << /X 10 0 R >> >>",
                        b"/X Do",
                    ),
                )])
                .collect::<Vec<_>>(),
                "",
            ),
        ),
        Case::new("page/signed", {
            basic_with(
                1,
                "<< /Type /Catalog /Pages 2 0 R /AcroForm << /SigFlags 3 /Fields [] >> >>",
            )
        }),
    ]
}

fn annotation_cases() -> Vec<Case> {
    let objects = annotation_objects();
    let replace = |id: u32, body: &str| build(&with_object(&objects, id, obj(body)), "");
    let page = |annots: &str| {
        replace(
            3,
            &format!(
                "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] /Contents 4 0 R /Annots {annots} >>"
            ),
        )
    };
    vec![
        Case::new("annots/not-array", page("5")),
        Case::new("annots/dangling", page("[5 0 R 99 0 R]")),
        Case::new("annots/non-references", page("[1 (x) /Y << /Subtype /Square >>]")),
        Case::new(
            "annots/array-cycle",
            build(
                &with_object(
                    &objects,
                    3,
                    obj("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] /Contents 4 0 R /Annots 20 0 R >>"),
                )
                .into_iter()
                .chain([(20, obj("[20 0 R 5 0 R]"))])
                .collect::<Vec<_>>(),
                "",
            ),
        ),
        Case::new("annots/is-page", page("[3 0 R]")),
        Case::new(
            "annots/rect-short",
            replace(5, "<< /Type /Annot /Subtype /Square /Rect [1 2] >>"),
        ),
        Case::new(
            "annots/rect-huge",
            replace(
                5,
                "<< /Type /Annot /Subtype /Square /Rect [-1e308 -1e308 1e308 1e308] /BS << /W 1e308 >> >>",
            ),
        ),
        Case::new(
            "annots/rect-types",
            replace(5, "<< /Type /Annot /Subtype /Square /Rect [(a) /b null true] >>"),
        ),
        Case::new(
            "annots/quadpoints-odd",
            replace(
                9,
                "<< /Type /Annot /Subtype /Highlight /Rect [72 690 300 720] /QuadPoints [1 2 3] >>",
            ),
        ),
        Case::new(
            "annots/quadpoints-huge-count",
            replace(
                9,
                &format!(
                    "<< /Type /Annot /Subtype /Highlight /Rect [72 690 300 720] /QuadPoints [{}] >>",
                    "1 ".repeat(80_000)
                ),
            ),
        ),
        Case::new(
            "annots/inklist-garbage",
            replace(
                7,
                "<< /Type /Annot /Subtype /Ink /Rect [50 300 250 400] /InkList [[1] [(a) /b] 3 [[[4]]]] >>",
            ),
        ),
        Case::new(
            "annots/inklist-many-points",
            replace(
                7,
                &format!(
                    "<< /Type /Annot /Subtype /Ink /Rect [50 300 250 400] /InkList [[{}]] >>",
                    "100 300 120 320 ".repeat(25_000)
                ),
            ),
        ),
        Case::new(
            "annots/ap-self-reference",
            build(
                &with_object(
                    &objects,
                    6,
                    stream(
                        "/Type /XObject /Subtype /Form /BBox [0 0 100 100] \
                         /Resources << /XObject << /Me 6 0 R >> >>",
                        b"/Me Do",
                    ),
                ),
                "",
            ),
        ),
        Case::new(
            "annots/ap-not-stream",
            replace(5, "<< /Type /Annot /Subtype /Square /Rect [100 100 200 200] /AP << /N 5 0 R >> >>"),
        ),
        Case::new(
            "annots/popup-parent-cycle",
            replace(
                11,
                "<< /Type /Annot /Subtype /Popup /Rect [420 600 560 700] /Parent 11 0 R /Popup 10 0 R >>",
            ),
        ),
        Case::new(
            "annots/irt-cycle",
            replace(
                10,
                "<< /Type /Annot /Subtype /Text /Rect [400 700 420 720] /IRT 10 0 R /Popup 11 0 R >>",
            ),
        ),
        Case::new(
            "annots/subtype-missing",
            replace(8, "<< /Type /Annot /Rect [300 500 500 560] >>"),
        ),
        Case::new(
            "annots/freetext-da-garbage",
            replace(
                8,
                "<< /Type /Annot /Subtype /FreeText /Rect [300 500 500 560] /Contents <FEFF00> /DA (/ Tf Tf Tf -1e308) >>",
            ),
        ),
        Case::new(
            "annots/color-types",
            replace(
                5,
                "<< /Type /Annot /Subtype /Square /Rect [100 100 200 200] /C [(r) 2 3 4 5] /IC 7 /CA (x) >>",
            ),
        ),
        Case::new(
            "annots/strings-invalid-utf16",
            replace(
                10,
                "<< /Type /Annot /Subtype /Text /Rect [400 700 420 720] /Contents <FEFFD800D800DC00> /T <FFFE41> /NM <FEFF> >>",
            ),
        ),
    ]
}

fn form_cases() -> Vec<Case> {
    let objects = form_objects();
    let replace = |id: u32, body: &str| build(&with_object(&objects, id, obj(body)), "");
    let catalog = |acro: &str| {
        replace(
            1,
            &format!("<< /Type /Catalog /Pages 2 0 R /AcroForm {acro} >>"),
        )
    };
    let mut deep_kids = with_object(
        &objects,
        1,
        obj("<< /Type /Catalog /Pages 2 0 R /AcroForm << /Fields [100 0 R] >> >>"),
    );
    let depth = 3000u32;
    for id in 100..100 + depth {
        let parent = if id == 100 {
            String::new()
        } else {
            format!("/Parent {} 0 R", id - 1)
        };
        deep_kids.push((
            id,
            obj(&format!("<< /T (f{id}) {parent} /Kids [{} 0 R] >>", id + 1)),
        ));
    }
    deep_kids.push((
        100 + depth,
        obj(&format!(
            "<< /Type /Annot /Subtype /Widget /FT /Tx /Parent {} 0 R /Rect [0 0 10 10] /P 3 0 R >>",
            99 + depth
        )),
    ));
    vec![
        Case::new("form/acroform-not-dict", catalog("7")),
        Case::new("form/fields-not-array", catalog("<< /Fields 5 0 R >>")),
        Case::new(
            "form/fields-dangling",
            catalog("<< /Fields [5 0 R 99 0 R] >>"),
        ),
        Case::new(
            "form/fields-non-references",
            catalog("<< /Fields [1 (x) /y << /FT /Tx >>] >>"),
        ),
        Case::new(
            "form/kids-self",
            replace(
                7,
                "<< /FT /Btn /Ff 49152 /T (choice) /V /A /Kids [7 0 R 8 0 R] >>",
            ),
        ),
        Case::new(
            "form/parent-cycle",
            replace(
                7,
                "<< /FT /Btn /Ff 49152 /T (choice) /V /A /Parent 8 0 R /Kids [8 0 R 9 0 R] >>",
            ),
        ),
        Case::new(
            "form/fields-listed-twice",
            catalog("<< /Fields [5 0 R 5 0 R 7 0 R 7 0 R] /DA (/Helv 0 Tf 0 g) >>"),
        ),
        Case::new("form/deep-kids", build(&deep_kids, "")),
        Case::new(
            "form/opt-garbage",
            replace(
                10,
                "<< /Type /Annot /Subtype /Widget /FT /Ch /Ff 131072 /T (city) \
                 /Opt [1 [2] << >> [(a)] [(a) (b) (c)] null] /V [3 (x)] /I [-1 999999999] /TI -4 \
                 /Rect [100 560 300 580] /P 3 0 R >>",
            ),
        ),
        Case::new(
            "form/value-types",
            replace(
                5,
                "<< /Type /Annot /Subtype /Widget /FT /Tx /T 42 /V [1 2] /MaxLen -1 /Q 99 \
                 /Rect [100 700 300 720] /P 3 0 R /DA 5 >>",
            ),
        ),
        Case::new(
            "form/flags-huge",
            replace(
                7,
                "<< /FT /Btn /Ff 9223372036854775807 /T (choice) /V /A /Kids [8 0 R 9 0 R] >>",
            ),
        ),
        Case::new(
            "form/da-garbage",
            catalog("<< /Fields [5 0 R] /DA (Tf Tf /Helv) /DR << /Font 5 0 R >> >>"),
        ),
        Case::new(
            "form/ap-states-garbage",
            replace(
                6,
                "<< /Type /Annot /Subtype /Widget /FT /Btn /T (agree) /V /Yes /AS 5 \
                 /Rect [100 660 120 680] /P 3 0 R /AP << /N << /Yes 6 0 R /Off (x) >> /D 7 >> >>",
            ),
        ),
        Case::new(
            "form/widget-page-missing",
            replace(
                5,
                "<< /Type /Annot /Subtype /Widget /FT /Tx /T (name) /V (Taro) \
                 /Rect [100 700 300 720] /P 88 0 R >>",
            ),
        ),
        Case::new(
            "form/xfa",
            catalog("<< /Fields [5 0 R] /XFA [(template) 12 0 R] >>"),
        ),
    ]
}

fn navigation_cases() -> Vec<Case> {
    let catalog =
        |extra: &str| basic_with(1, &format!("<< /Type /Catalog /Pages 2 0 R {extra} >>"));
    vec![
        Case::new(
            "outline/next-self",
            basic_with(9, "<< /Title (Loop) /Parent 8 0 R /Dest [5 0 R /Fit] /Next 9 0 R /Prev 9 0 R >>"),
        ),
        Case::new(
            "outline/first-self",
            basic_with(9, "<< /Title (Loop) /Parent 8 0 R /First 9 0 R /Last 9 0 R /Count 1 >>"),
        ),
        Case::new(
            "outline/root-cycle",
            basic_with(8, "<< /Type /Outlines /First 8 0 R /Last 8 0 R /Count 2147483647 >>"),
        ),
        Case::new(
            "outline/dest-garbage",
            basic_with(9, "<< /Title 5 /Parent 8 0 R /Dest [(x) /XYZ (a) null 1e308] /A 7 0 R >>"),
        ),
        Case::new(
            "outline/named-dest-missing",
            basic_with(9, "<< /Title (Named) /Parent 8 0 R /Dest (nowhere) >>"),
        ),
        Case::new(
            "pagelabels/kids-self",
            build(
                &with_object(
                    &basic_objects(),
                    1,
                    obj("<< /Type /Catalog /Pages 2 0 R /PageLabels 10 0 R >>"),
                )
                .into_iter()
                .chain([(10, obj("<< /Kids [10 0 R] >>"))])
                .collect::<Vec<_>>(),
                "",
            ),
        ),
        Case::new(
            "pagelabels/nums-garbage",
            catalog("/PageLabels << /Nums [(a) 1 -5 << /S /Z /St -9223372036854775808 >> 2147483647 << /P 5 >>] >>"),
        ),
        Case::new(
            "pagelabels/nums-odd",
            catalog("/PageLabels << /Nums [0] >>"),
        ),
        Case::new(
            "names/dests-cycle",
            build(
                &with_object(
                    &basic_objects(),
                    1,
                    obj("<< /Type /Catalog /Pages 2 0 R /Names << /Dests 10 0 R >> /Dests 11 0 R >>"),
                )
                .into_iter()
                .chain([
                    (10, obj("<< /Kids [10 0 R] /Limits [(a) (z)] >>")),
                    (11, obj("<< /a 11 0 R >>")),
                ])
                .collect::<Vec<_>>(),
                "",
            ),
        ),
        Case::new(
            "viewer/direction-types",
            catalog("/ViewerPreferences << /Direction (R2L) >>"),
        ),
        Case::new(
            "viewer/preferences-self",
            build(
                &with_object(
                    &basic_objects(),
                    1,
                    obj("<< /Type /Catalog /Pages 2 0 R /ViewerPreferences 10 0 R >>"),
                )
                .into_iter()
                .chain([(10, obj("10 0 R"))])
                .collect::<Vec<_>>(),
                "",
            ),
        ),
    ]
}

fn size_cases() -> Vec<Case> {
    // Many pages and many objects: should finish within the time limit.
    let pages = 2000u32;
    let mut objects = vec![(1, obj("<< /Type /Catalog /Pages 2 0 R >>"))];
    let kids: Vec<String> = (0..pages).map(|i| format!("{} 0 R", 10 + i * 2)).collect();
    objects.push((
        2,
        obj(&format!(
            "<< /Type /Pages /Kids [{}] /Count {pages} /MediaBox [0 0 300 300] >>",
            kids.join(" ")
        )),
    ));
    for i in 0..pages {
        let id = 10 + i * 2;
        objects.push((
            id,
            obj(&format!(
                "<< /Type /Page /Parent 2 0 R /Contents {} 0 R >>",
                id + 1
            )),
        ));
        objects.push((
            id + 1,
            stream("", format!("0 0 1 rg {i} 0 10 10 re f").as_bytes()),
        ));
    }
    let mut sparse = basic_objects();
    // One object far above the rest: the classic xref table then lists every
    // number up to it (about 4 MB of entries). Larger only makes the file
    // bigger, which the size cases above already cover.
    sparse.push((200_000, obj("null")));
    vec![
        Case::new("size/many-pages", build(&objects, "")),
        Case::new("size/sparse-object-numbers", build(&sparse, "")),
        Case::new(
            "size/long-string",
            basic_with(
                9,
                &format!(
                    "<< /Title ({}) /Parent 8 0 R /Dest [5 0 R /Fit] >>",
                    "x".repeat(4 * 1024 * 1024)
                ),
            ),
        ),
        Case::new(
            "size/long-name",
            basic_with(
                7,
                &format!(
                    "<< /Type /Font /Subtype /Type1 /BaseFont /{} >>",
                    "N".repeat(1024 * 1024)
                ),
            ),
        ),
    ]
}

// ---------------------------------------------------------------------------
// Builders

fn obj(body: &str) -> Vec<u8> {
    body.as_bytes().to_vec()
}

fn stream(dict: &str, data: &[u8]) -> Vec<u8> {
    let mut out = format!("<< {dict} /Length {} >>\nstream\n", data.len()).into_bytes();
    out.extend_from_slice(data);
    out.extend_from_slice(b"\nendstream");
    out
}

fn deflate(data: &[u8]) -> Vec<u8> {
    let mut encoder = flate2::write::ZlibEncoder::new(Vec::new(), flate2::Compression::best());
    // Writing to a Vec cannot fail.
    let _ = encoder.write_all(data);
    encoder.finish().unwrap_or_default()
}

/// Serialize objects with a classic cross-reference table.
fn build(objects: &[(u32, Vec<u8>)], trailer_extra: &str) -> Vec<u8> {
    let mut out = b"%PDF-1.7\n%\xE2\xE3\xCF\xD3\n".to_vec();
    let size = objects.iter().map(|(id, _)| id + 1).max().unwrap_or(1);
    let mut offsets = vec![None; size as usize];
    for (id, body) in objects {
        offsets[*id as usize] = Some(out.len());
        out.extend_from_slice(format!("{id} 0 obj\n").as_bytes());
        out.extend_from_slice(body);
        out.extend_from_slice(b"\nendobj\n");
    }
    let xref = out.len();
    let mut table = format!("xref\n0 {size}\n");
    for (id, offset) in offsets.iter().enumerate() {
        match offset {
            Some(offset) => {
                let _ = write!(table, "{offset:010} 00000 n\r\n");
            }
            None if id == 0 => table.push_str("0000000000 65535 f\r\n"),
            None => table.push_str("0000000000 00001 f\r\n"),
        }
    }
    let _ = write!(
        table,
        "trailer\n<< /Size {size} /Root 1 0 R {trailer_extra} >>\nstartxref\n{xref}\n%%EOF\n"
    );
    out.extend_from_slice(table.as_bytes());
    out
}

/// Serialize with a cross-reference stream, placing `compressed` objects
/// `(object, container, index)` inside object streams.
fn build_with_compressed(objects: &[(u32, Vec<u8>)], compressed: &[(u32, u32, u32)]) -> Vec<u8> {
    let mut out = b"%PDF-1.7\n%\xE2\xE3\xCF\xD3\n".to_vec();
    let max_listed = objects.iter().map(|(id, _)| *id).max().unwrap_or(0);
    let max_compressed = compressed.iter().map(|(id, _, _)| *id).max().unwrap_or(0);
    let xref_id = max_listed.max(max_compressed) + 1;
    let size = xref_id + 1;
    let mut rows = vec![[0u8, 0, 0, 0, 0, 0, 0]; size as usize];
    rows[0] = [0, 0, 0, 0, 0, 0xFF, 0xFF];
    for (id, body) in objects {
        let offset = out.len() as u32;
        let o = offset.to_be_bytes();
        rows[*id as usize] = [1, o[0], o[1], o[2], o[3], 0, 0];
        out.extend_from_slice(format!("{id} 0 obj\n").as_bytes());
        out.extend_from_slice(body);
        out.extend_from_slice(b"\nendobj\n");
    }
    for (id, container, index) in compressed {
        let c = container.to_be_bytes();
        let i = (*index as u16).to_be_bytes();
        rows[*id as usize] = [2, c[0], c[1], c[2], c[3], i[0], i[1]];
    }
    let xref = out.len() as u32;
    let x = xref.to_be_bytes();
    rows[xref_id as usize] = [1, x[0], x[1], x[2], x[3], 0, 0];
    let data: Vec<u8> = rows.concat();
    out.extend_from_slice(format!("{xref_id} 0 obj\n").as_bytes());
    out.extend_from_slice(&stream(
        &format!("/Type /XRef /Size {size} /W [1 4 2] /Root 1 0 R"),
        &data,
    ));
    out.extend_from_slice(format!("\nendobj\nstartxref\n{xref}\n%%EOF\n").as_bytes());
    out
}

/// A cross-reference stream with a malformed `/W` or `/Index`.
fn xref_stream(w: &str, index: Option<&str>) -> Vec<u8> {
    let good = build_with_compressed(&basic_objects(), &[]);
    let index = index.map(|i| format!(" /Index {i}")).unwrap_or_default();
    replace_once(&good, b"/W [1 4 2]", format!("{w}{index}").as_bytes())
}

trait PdfBytes {
    fn retrailer(self, root: &str) -> Vec<u8>;
    fn splice_entry(self, object: usize, entry: &str) -> Vec<u8>;
}

impl PdfBytes for Vec<u8> {
    /// Replace `/Root 1 0 R` in the trailer.
    fn retrailer(self, root: &str) -> Vec<u8> {
        replace_last(&self, b"/Root 1 0 R", root.as_bytes())
    }

    /// Replace the classic xref entry of `object` (20-byte lines after `0 N`).
    fn splice_entry(mut self, object: usize, entry: &str) -> Vec<u8> {
        let xref = xref_offset(&self);
        let Some(header_end) = self[xref + 5..].iter().position(|&b| b == b'\n') else {
            return self;
        };
        let at = xref + 5 + header_end + 1 + object * 20;
        if at + 18 <= self.len() && entry.len() == 18 {
            self[at..at + 18].copy_from_slice(entry.as_bytes());
        }
        self
    }
}

/// Offset of the last classic `xref` keyword (not the one inside `startxref`).
fn xref_offset(pdf: &[u8]) -> usize {
    rfind(pdf, b"\nxref\n").map_or(0, |at| at + 1)
}

fn rfind(haystack: &[u8], needle: &[u8]) -> Option<usize> {
    haystack
        .windows(needle.len())
        .rposition(|window| window == needle)
}

fn replace_once(haystack: &[u8], from: &[u8], to: &[u8]) -> Vec<u8> {
    match haystack
        .windows(from.len())
        .position(|window| window == from)
    {
        Some(at) => [&haystack[..at], to, &haystack[at + from.len()..]].concat(),
        None => haystack.to_vec(),
    }
}

fn replace_last(haystack: &[u8], from: &[u8], to: &[u8]) -> Vec<u8> {
    match rfind(haystack, from) {
        Some(at) => [&haystack[..at], to, &haystack[at + from.len()..]].concat(),
        None => haystack.to_vec(),
    }
}

fn fnv1a(bytes: &[u8]) -> u64 {
    bytes.iter().fold(0xcbf2_9ce4_8422_2325, |hash, &byte| {
        (hash ^ u64::from(byte)).wrapping_mul(0x0100_0000_01b3)
    })
}

/// Small deterministic generator so the corpus is identical on every run.
struct Lcg(u64);

impl Lcg {
    fn new(seed: u64) -> Self {
        Self(seed ^ 0x9E37_79B9_7F4A_7C15)
    }

    fn next(&mut self) -> u64 {
        self.0 = self
            .0
            .wrapping_mul(6_364_136_223_846_793_005)
            .wrapping_add(1_442_695_040_888_963_407);
        self.0 >> 33
    }

    fn below(&mut self, bound: usize) -> usize {
        if bound == 0 {
            0
        } else {
            (self.next() % bound as u64) as usize
        }
    }

    fn bytes(&mut self, len: usize) -> Vec<u8> {
        (0..len).map(|_| self.next() as u8).collect()
    }
}
