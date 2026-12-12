"""Generate the deterministic RC4-128 integration fixture (PDF 1.4, revision 3)."""

from hashlib import md5
from pathlib import Path
from struct import pack


PADDING = bytes.fromhex(
    "28bf4e5e4e758a4164004e56fffa01082e2e00b6d0683e802f0ca9fe6453697a"
)
FILE_ID = md5(b"PDF no App integration fixture").digest()
PERMISSIONS = -4


def rc4(key, data):
    state = list(range(256))
    j = 0
    for i in range(256):
        j = (j + state[i] + key[i % len(key)]) % 256
        state[i], state[j] = state[j], state[i]
    i = j = 0
    output = bytearray()
    for byte in data:
        i = (i + 1) % 256
        j = (j + state[i]) % 256
        state[i], state[j] = state[j], state[i]
        output.append(byte ^ state[(state[i] + state[j]) % 256])
    return bytes(output)


def pad(password):
    return (password + PADDING)[:32]


def strengthen(data):
    digest = md5(data).digest()
    for _ in range(50):
        digest = md5(digest).digest()
    return digest


def rc4_rounds(key, data):
    for round_number in range(20):
        data = rc4(bytes(byte ^ round_number for byte in key), data)
    return data


def make_pdf(password=b"test1234", *, revision=3):
    user_password = pad(password)
    owner_password = pad(b"fixture-owner")
    # PDF 1.7 reference, algorithm 3 (owner entry).
    if revision == 2:
        owner = rc4(md5(owner_password).digest()[:5], user_password)
    elif revision == 3:
        owner = rc4_rounds(strengthen(owner_password), user_password)
    else:
        raise ValueError("Only security handler revisions 2 and 3 are supported")

    # Algorithm 2 (file key) and algorithms 4/5 (user entry).
    key_input = user_password + owner + pack("<i", PERMISSIONS) + FILE_ID
    if revision == 2:
        key = md5(key_input).digest()[:5]
        user = rc4(key, PADDING)
    else:
        key = strengthen(key_input)
        user = rc4_rounds(key, md5(PADDING + FILE_ID).digest()) + bytes(16)
    encryption = (
        f"<< /Filter /Standard /V {revision - 1} /Length {len(key) * 8} "
        f"/R {revision} /P {PERMISSIONS} "
        f"/O <{owner.hex()}> /U <{user.hex()}> >>"
    ).encode("ascii")

    # Algorithm 1 derives the key for stream object 4, generation 0.
    object_key = md5(key + bytes([4, 0, 0, 0, 0])).digest()[: min(len(key) + 5, 16)]
    stream = rc4(object_key, b"0 0.3 0.7 rg 40 40 100 100 re f\n")
    objects = [
        b"<< /Type /Catalog /Pages 2 0 R >>",
        b"<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
        b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 200] /Contents 4 0 R >>",
        f"<< /Length {len(stream)} >>\nstream\n".encode("ascii")
        + stream
        + b"\nendstream",
        encryption,
    ]
    pdf = bytearray(b"%PDF-1.4\n%\xe2\xe3\xcf\xd3\n")
    offsets = []
    for number, obj in enumerate(objects, 1):
        offsets.append(len(pdf))
        pdf.extend(f"{number} 0 obj\n".encode("ascii") + obj + b"\nendobj\n")
    xref = len(pdf)
    pdf.extend(b"xref\n0 6\n0000000000 65535 f \n")
    for offset in offsets:
        pdf.extend(f"{offset:010} 00000 n \n".encode("ascii"))
    pdf.extend(
        (
            f"trailer\n<< /Size 6 /Root 1 0 R /Encrypt 5 0 R "
            f"/ID [<{FILE_ID.hex()}> <{FILE_ID.hex()}>] >>\n"
            f"startxref\n{xref}\n%%EOF\n"
        ).encode("ascii")
    )
    return pdf


if __name__ == "__main__":
    fixture = (
        Path(__file__).resolve().parents[2]
        / "app/integration_test/assets/password_protected.pdf"
    )
    fixture.parent.mkdir(parents=True, exist_ok=True)
    fixture.write_bytes(make_pdf())

    from embed_test_pdfs import main as embed

    embed()
