"""Generate the synthetic AcroForm integration-test asset."""

from pathlib import Path


def stream(dictionary: bytes, content: bytes) -> bytes:
    return (
        b"<< " + dictionary + f" /Length {len(content)} >>\n".encode()
        + b"stream\n" + content + b"\nendstream"
    )


def make_pdf() -> bytes:
    appearance = b"/Type /XObject /Subtype /Form /BBox [0 0 20 20]"
    objects = [
        b"<< /Type /Catalog /Pages 2 0 R /AcroForm "
        b"<< /Fields [5 0 R 6 0 R 7 0 R 10 0 R] /DR "
        b"<< /Font << /Helv 11 0 R >> >> /DA (/Helv 12 Tf 0 g) >> >>",
        b"<< /Type /Pages /Count 1 /Kids [3 0 R] >>",
        b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 320 480] "
        b"/Contents 4 0 R /Resources << >> /Annots [5 0 R 6 0 R 8 0 R 9 0 R 10 0 R] >>",
        stream(b"", b""),
        b"<< /Type /Annot /Subtype /Widget /FT /Tx /T (name) "
        b"/Rect [30 400 220 430] /P 3 0 R /F 4 /V () >>",
        b"<< /Type /Annot /Subtype /Widget /FT /Btn /T (consent) "
        b"/Rect [30 340 50 360] /P 3 0 R /F 4 /V /Off /AS /Off "
        b"/AP << /N << /Off 12 0 R /Yes 13 0 R >> >> >>",
        b"<< /FT /Btn /Ff 32768 /T (delivery) /Kids [8 0 R 9 0 R] /V /Off >>",
        b"<< /Type /Annot /Subtype /Widget /Parent 7 0 R "
        b"/Rect [30 280 50 300] /P 3 0 R /F 4 /AS /Off "
        b"/AP << /N << /Off 12 0 R /Email 13 0 R >> >> >>",
        b"<< /Type /Annot /Subtype /Widget /Parent 7 0 R "
        b"/Rect [85 280 105 300] /P 3 0 R /F 4 /AS /Off "
        b"/AP << /N << /Off 12 0 R /Post 13 0 R >> >> >>",
        b"<< /Type /Annot /Subtype /Widget /FT /Ch /Ff 131072 /T (region) "
        b"/Rect [30 210 220 240] /P 3 0 R /F 4 "
        b"/Opt [[(east) (East)] [(west) (West)]] /V (east) >>",
        b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
        stream(appearance, b"0 G 1 1 18 18 re S"),
        stream(appearance, b"0 G 1 1 18 18 re S 4 4 12 12 re f"),
    ]
    pdf = bytearray(b"%PDF-1.7\n%\xe2\xe3\xcf\xd3\n")
    offsets = [0]
    for number, body in enumerate(objects, start=1):
        offsets.append(len(pdf))
        pdf.extend(f"{number} 0 obj\n".encode() + body + b"\nendobj\n")
    xref = len(pdf)
    pdf.extend(f"xref\n0 {len(offsets)}\n0000000000 65535 f \n".encode())
    for offset in offsets[1:]:
        pdf.extend(f"{offset:010} 00000 n \n".encode())
    pdf.extend(
        f"trailer\n<< /Size {len(offsets)} /Root 1 0 R >>\n"
        f"startxref\n{xref}\n%%EOF\n".encode()
    )
    return bytes(pdf)


if __name__ == "__main__":
    root = Path(__file__).resolve().parents[2]
    (root / "app/integration_test/assets/acroform.pdf").write_bytes(make_pdf())

    from embed_test_pdfs import main as embed

    embed()
