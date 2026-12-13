"""Write a Markdown report for the Android or iOS release build."""

import argparse
import json
import os
from pathlib import Path, PurePosixPath
import plistlib
import re
import shutil
import subprocess
from zipfile import BadZipFile, ZipFile


# App-specific assets from licenses.dart and gen_third_party_licenses.py,
# plus Flutter's automatically generated notices for SDK and pub packages.
LICENSE_ASSETS = (
    "assets/licenses/LICENSE.txt",
    "assets/licenses/NOTICE.txt",
    "assets/licenses/pdfium.txt",
    "assets/licenses/rust.txt",
    "NOTICES.Z",
)
DEBUG_LIBRARY = re.compile(
    r"lib(?:vklayer_.*|asan.*|hwasan.*|ubsan.*|clang_rt\."
    r"(?:asan|hwasan|ubsan)[^/]*|lldb-server|gdbserver)\.so",
    re.IGNORECASE,
)


class Report:
    def __init__(self, platform):
        self.lines = [f"# {platform} release audit", ""]
        self.errors = []
        self.warnings = []

    def table(self, title, headers, rows):
        self.lines.extend([f"### {title}", ""])
        for row in (headers, ["---"] * len(headers), *rows):
            cells = [str(value).replace("\n", " ").replace("|", r"\|") for value in row]
            self.lines.append("| " + " | ".join(cells) + " |")
        self.lines.append("")

    def licenses(self, sizes):
        self.table("License assets", ("Flutter asset", "Bytes"), [
            (name, sizes.get(name) or "Missing or empty") for name in LICENSE_ASSETS
        ])
        for name in LICENSE_ASSETS:
            if not sizes.get(name):
                self.errors.append(f"Missing or empty license asset: {name}")

    def write(self, output):
        for level, messages in (("Errors", self.errors), ("Warnings", self.warnings)):
            if messages:
                self.lines.extend([f"## {level}", "", *(f"- {msg}" for msg in messages), ""])
        result = "Failed" if self.errors else "Passed"
        self.lines.append(f"**Result: {result}**")
        markdown = "\n".join(self.lines) + "\n"
        output.write_text(markdown, encoding="utf-8")
        if summary := os.environ.get("GITHUB_STEP_SUMMARY"):
            with Path(summary).open("a", encoding="utf-8") as stream:
                stream.write(markdown)
        for warning in self.warnings:
            print(f"::warning::{warning}")
        for error in self.errors:
            print(f"::error::{error}")


SHIPPED_ABIS = ("arm64-v8a", "x86_64")
# Every shipped ABI must carry these (Dart AOT, engine, Rust core, PDFium and
# the native bridges). A missing one means the app cannot start or open PDFs.
REQUIRED_LIBRARIES = (
    "libapp.so",
    "libflutter.so",
    "librust_lib_pdf_no_app.so",
    "libpdfium.so",
    "libpdfrx_pdfium_gate.so",
    "libdartjni.so",
)


def audit_archive(path, report, expected_abis):
    report.lines.extend([f"## {path.name}", ""])
    prefix = "base/" if path.suffix == ".aab" else ""
    with ZipFile(path) as archive:
        entries = [entry for entry in archive.infolist() if not entry.is_dir()]
    report.table("Package size", ("Measurement", "Bytes"), [
        ("Archive on disk", path.stat().st_size),
        ("Total uncompressed entries", sum(entry.file_size for entry in entries)),
    ])
    libraries = sorted(
        (entry for entry in entries if entry.filename.endswith(".so")),
        key=lambda entry: entry.filename,
    )
    report.table("Native libraries", ("Archive entry", "Bytes", "Compressed bytes"), [
        (entry.filename, entry.file_size, entry.compress_size) for entry in libraries
    ] or [("None", "—", "—")])
    present = {
        (PurePosixPath(entry.filename).parent.name, PurePosixPath(entry.filename).name)
        for entry in libraries
    }
    for abi in expected_abis:
        for name in REQUIRED_LIBRARIES:
            if (abi, name) not in present:
                report.errors.append(f"{path.name}: missing {abi}/{name}")
    for entry in libraries:
        if DEBUG_LIBRARY.fullmatch(PurePosixPath(entry.filename).name):
            report.errors.append(f"{path.name}: debug-only library {entry.filename}")
        # D-019: the first release ships 64-bit ABIs only.
        abi = PurePosixPath(entry.filename).parent.name
        if abi not in SHIPPED_ABIS:
            report.errors.append(f"{path.name}: library for unshipped ABI {entry.filename}")
    sizes = {entry.filename: entry.file_size for entry in entries}
    report.licenses({
        name: sizes.get(f"{prefix}assets/flutter_assets/{name}") for name in LICENSE_ASSETS
    })


def sdk_tool(name, sdk, pattern, version_part):
    if executable := shutil.which(name):
        return executable
    if sdk:
        candidates = [path for path in Path(sdk).glob(pattern) if os.access(path, os.X_OK)]
        if candidates:
            return str(max(candidates, key=lambda path: (
                tuple(map(int, re.findall(r"\d+", path.parts[version_part]))),
                path.as_posix(),
            )))
    return None


def command(*args):
    return subprocess.run(args, check=True, text=True, encoding="utf-8",
                          stdout=subprocess.PIPE).stdout


def parse_debuggable(xml):
    if not re.search(r"^[ \t]*E: application\b", xml, re.MULTILINE):
        raise ValueError("aapt2 did not find an application element")
    values = re.findall(
        r"^[ \t]*A: (?:android|http://schemas\.android\.com/apk/res/android)"
        r":debuggable(?:\([^)]*\))?=([^\n]*)$",
        xml, re.MULTILINE,
    )
    debuggable = False
    for value in values:
        value = value.partition(" (Raw:")[0].strip().removeprefix("(type 0x12)").strip()
        if value == "true":
            debuggable = True
        elif re.fullmatch(r"0x[0-9a-fA-F]+", value):
            debuggable |= int(value, 16) != 0
        elif value != "false":
            raise ValueError(f"Unrecognized android:debuggable value: {value}")
    return debuggable


def audit_manifest(path, report):
    sdk = os.environ.get("ANDROID_HOME") or os.environ.get("ANDROID_SDK_ROOT")
    aapt2 = sdk_tool("aapt2", sdk, "build-tools/*/aapt2", -2)
    if aapt2:
        permissions = re.findall(
            r"^[ \t]*uses-permission[^:\n]*:[ \t]+name='([^']+)'",
            command(aapt2, "dump", "permissions", str(path)), re.MULTILINE,
        )
        xml = command(aapt2, "dump", "xmltree", str(path), "--file", "AndroidManifest.xml")
        debuggable = parse_debuggable(xml)
        reader = "aapt2"
    else:
        analyzer = sdk_tool("apkanalyzer", sdk, "cmdline-tools/*/bin/apkanalyzer", -3)
        if not analyzer:
            raise ValueError("Neither aapt2 nor apkanalyzer is available")
        permissions = command(analyzer, "manifest", "permissions", str(path)).split()
        value = command(analyzer, "manifest", "debuggable", str(path)).strip()
        if value not in {"true", "false"}:
            raise ValueError(f"Unrecognized android:debuggable value: {value}")
        debuggable = value == "true"
        reader = "apkanalyzer"
    permissions = sorted(set(permissions))
    report.table(f"AndroidManifest.xml ({reader})", ("Check", "Value"), [
        ("Permissions", ", ".join(permissions) or "None"),
        ("android:debuggable", str(debuggable).lower()),
    ])
    if debuggable:
        report.errors.append(f"{path.name}: android:debuggable is true")
    for permission in permissions:
        # AndroidX core declares <applicationId>.DYNAMIC_RECEIVER_NOT_EXPORTED_PERMISSION
        # (signature-level, app-internal) for non-exported dynamic receivers.
        if permission != "android.permission.INTERNET" and not permission.endswith(
            ".DYNAMIC_RECEIVER_NOT_EXPORTED_PERMISSION"
        ):
            report.warnings.append(f"{path.name}: unexpected permission {permission}")


def audit_android(build, report, aab_only=False):
    paths = [build / "outputs/bundle/release/app-release.aab"]
    if not aab_only:
        paths.extend(
            build / "outputs/flutter-apk" / f"app-{abi}-release.apk"
            for abi in SHIPPED_ABIS
        )
    for path in paths:
        # The bundle carries every shipped ABI; a split APK carries its own only.
        abis = SHIPPED_ABIS if path.suffix == ".aab" else (path.name.removeprefix("app-").removesuffix("-release.apk"),)
        try:
            audit_archive(path, report, abis)
            if path.suffix == ".apk":
                audit_manifest(path, report)
        except (OSError, BadZipFile, ValueError, subprocess.CalledProcessError) as error:
            report.errors.append(f"{path.name}: {error}")


def file_size(path):
    return path.stat().st_size if path.is_file() and not path.is_symlink() else 0


def tree_size(path):
    if path.is_dir() and not path.is_symlink():
        return sum(file_size(entry) for entry in path.rglob("*"))
    return file_size(path)


def audit_ios(app, report):
    report.lines.extend([f"Bundle: `{app.name}`", ""])
    report.table("App size", ("Measurement", "Bytes"), [
        ("Uncompressed regular files", tree_size(app)),
    ])
    frameworks_dir = app / "Frameworks"
    frameworks = sorted(frameworks_dir.iterdir()) if frameworks_dir.is_dir() else []
    report.table("Frameworks", ("Entry", "Bytes"), [
        (framework.name, tree_size(framework)) for framework in frameworks
    ] or [("None", "—")])
    privacy = sorted(path.relative_to(app).as_posix() for path in app.rglob("PrivacyInfo.xcprivacy"))
    report.table("Privacy manifest", ("File", "Location"), [
        ("PrivacyInfo.xcprivacy", ", ".join(privacy) or "Missing"),
    ])
    assets = frameworks_dir / "App.framework/flutter_assets"
    report.licenses({name: file_size(assets / name) for name in LICENSE_ASSETS})
    with (app / "Info.plist").open("rb") as stream:
        info = plistlib.load(stream)
    keys = ["UIRequiredDeviceCapabilities", "ITSAppUsesNonExemptEncryption"]
    usage_keys = sorted(key for key in info if "UsageDescription" in key)
    rows = [(key, json.dumps(info[key], ensure_ascii=False) if key in info else "Absent")
            for key in keys + usage_keys]
    if not usage_keys:
        rows.append(("UsageDescription keys", "None"))
    report.table("Info.plist", ("Key", "Value"), rows)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("platform", choices=("android", "ios"))
    parser.add_argument("build", type=Path, help="Android build/app or iOS .app bundle")
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--aab-only", action="store_true", help="Skip Android split APK checks")
    args = parser.parse_args()
    if args.aab_only and args.platform != "android":
        parser.error("--aab-only requires the android platform")
    report = Report("Android" if args.platform == "android" else "iOS")
    if args.platform == "android":
        audit_android(args.build, report, aab_only=args.aab_only)
    else:
        try:
            audit_ios(args.build, report)
        except (OSError, ValueError, plistlib.InvalidFileException) as error:
            report.errors.append(f"{args.build}: {error}")
    report.write(args.output)
    return int(bool(report.errors))


if __name__ == "__main__":
    raise SystemExit(main())
