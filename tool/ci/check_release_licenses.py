#!/usr/bin/env python3
"""Check the license assets in APKs, AABs, IPAs or an unsigned iOS app."""

import argparse
import gzip
import zlib
from pathlib import Path, PurePosixPath
from zipfile import BadZipFile, ZipFile


LICENSE_FILES = (
    "LICENSE.txt", "NOTICE.txt", "pdfium.txt", "rust.txt",
    "android_ml_kit.txt", "android_sdk_notices.json",
)
PACKAGES = (
    "google_mobile_ads",
    "in_app_purchase",
    "in_app_purchase_android",
    "in_app_purchase_storekit",
    "pdfrx",
    "flutter_rust_bridge",
)
IOS_ASSETS = "Frameworks/App.framework/flutter_assets"
NOTICE_SEPARATOR = "\n" + "-" * 80 + "\n"


def check_assets(prefix, read):
    errors = []

    def read_asset(name):
        try:
            return read(f"{prefix}/{name}")
        except (FileNotFoundError, KeyError):
            return None

    for name in LICENSE_FILES:
        relative = f"assets/licenses/{name}"
        if not (read_asset(relative) or b"").strip():
            errors.append(f"{prefix}/{relative} is missing or empty")

    compressed = read_asset("NOTICES.Z")
    plain = read_asset("NOTICES") if compressed is None else None
    if compressed is None and plain is None:
        errors.append(f"{prefix}/NOTICES.Z and {prefix}/NOTICES are missing")
    notice_path = f"{prefix}/" + ("NOTICES.Z" if compressed is not None else "NOTICES")
    try:
        notices = (gzip.decompress(compressed) if compressed is not None else plain or b"")
        notices = notices.decode("utf-8").replace("\r\n", "\n")
    except (OSError, EOFError, ValueError, zlib.error) as error:
        errors.append(f"{notice_path} cannot be decoded: {error}")
        notices = ""

    # Flutter groups packages with identical license text in a shared header.
    packages = set()
    for section in notices.split(NOTICE_SEPARATOR):
        names, separator, body = section.partition("\n\n")
        if separator and body.strip():
            packages.update(names.splitlines())
    for package in PACKAGES:
        if package not in packages:
            errors.append(f"{notice_path} has no notice for package {package}")
    return errors


def check_artifact(path):
    if path.suffix == ".app":
        return check_assets(IOS_ASSETS, lambda name: (path / name).read_bytes())

    with ZipFile(path) as archive:
        if path.suffix == ".ipa":
            # Directory records are optional in ZIP files, so inspect member paths.
            apps = {
                member.parts[1]
                for member in map(PurePosixPath, archive.namelist())
                if len(member.parts) >= 2
                and member.parts[0] == "Payload"
                and member.parts[1].endswith(".app")
            }
            if len(apps) != 1:
                return ["expected one Payload/*.app in the IPA"]
            prefix = f"Payload/{apps.pop()}/{IOS_ASSETS}"
        else:
            prefix = "assets/flutter_assets"
            if path.suffix == ".aab":
                prefix = f"base/{prefix}"
        return check_assets(prefix, archive.read)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("artifacts", nargs="+", type=Path)
    failed = False
    for path in parser.parse_args().artifacts:
        try:
            errors = check_artifact(path)
        except (OSError, BadZipFile, RuntimeError) as error:
            errors = [f"cannot read distribution: {error}"]
        for error in errors:
            message = f"{path}: {error}"
            message = message.replace("%", "%25").replace("\r", "%0D").replace("\n", "%0A")
            print(f"::error::{message}")
        if not errors:
            print(f"License assets and Flutter notices verified: {path}")
        failed |= bool(errors)
    return int(failed)


if __name__ == "__main__":
    raise SystemExit(main())
