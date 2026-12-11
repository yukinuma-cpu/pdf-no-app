"""Check the AES-256 R6 fixture with an independent PDF engine."""

import subprocess
import sys


def qpdf(*args):
    return subprocess.run(
        ["qpdf", *args], text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT
    )


def check(source):
    password = "--password=compat-open"
    checked = qpdf(password, "--check", source)
    if checked.returncode:
        raise SystemExit(checked.stdout)
    rejected = qpdf("--password=incorrect", "--check", source)
    if rejected.returncode != 2 or "invalid password" not in rejected.stdout.lower():
        raise SystemExit(f"Expected invalid password, got {rejected.returncode}: {rejected.stdout}")

    encryption = qpdf(password, "--show-encryption", source)
    if encryption.returncode:
        raise SystemExit(encryption.stdout)
    expected = {
        "R = 6",
        "Supplied password is user password",
        "extract for accessibility: allowed",
        "extract for any purpose: not allowed",
        "print low resolution: allowed",
        "print high resolution: not allowed",
        "modify document assembly: not allowed",
        "modify forms: not allowed",
        "modify annotations: not allowed",
        "modify other: not allowed",
        "modify anything: not allowed",
        "stream encryption method: AESv3",
        "string encryption method: AESv3",
        "file encryption method: AESv3",
    }
    missing = expected.difference(line.strip() for line in encryption.stdout.splitlines())
    if missing:
        raise SystemExit(f"Missing encryption properties: {sorted(missing)}\n{encryption.stdout}")
    print("qpdf verified AES-256 R6, password authentication, and permissions.")


if __name__ == "__main__":
    check(sys.argv[1])
