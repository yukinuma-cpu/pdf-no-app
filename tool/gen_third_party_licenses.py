#!/usr/bin/env python3
"""アプリに同梱するサードパーティライセンス一覧を生成する。

- Rust: app/rust の依存（ターゲット: Android/iOS で実際にリンクされうる通常依存）を cargo metadata から列挙し、
  各クレートのライセンス原文ファイルを連結して app/assets/licenses/rust.txt に出力する。
- フォント: Rust に同梱する Noto Sans JP と、iOS に同梱する Noto Sans SC/TC の表示項目を rust.txt に加える。
- PDFium: pdfrx が同梱する PDFium（bblanchon/pdfium-binaries chromium/8125）の licenses/ を
  third_party/pdfium-licenses/ から連結して app/assets/licenses/pdfium.txt に出力する。
- Android: Google Maven の AAR が配布する第三者通知を android_sdk_notices.json に収録する。
- Dart/Flutter パッケージは Flutter の LicenseRegistry が pub パッケージの LICENSE を自動収集するため対象外。

使い方: python tool/gen_third_party_licenses.py [--check] [--offline]
--offline: Cargo と Gradle のキャッシュのみを使う。
--check: 生成結果が既存の出力ファイルと一致しなければ終了コード 1（CI 用）。
"""
import hashlib
import io
import json
import os
import subprocess
import sys
import time
from pathlib import Path
from urllib.request import urlopen
from zipfile import BadZipFile, ZipFile

ROOT = Path(__file__).resolve().parent.parent
OUT = ROOT / "app/assets/licenses"
PDFIUM_SRC = ROOT / "third_party/pdfium-licenses"
NOTO_LICENSE = ROOT / "app/rust/assets/fonts/OFL.txt"
IOS_NOTO_LICENSE = ROOT / "app/ios/Runner/CJKFonts/OFL.txt"
LICENSE_NAMES = ("LICENSE", "LICENCE", "COPYING", "NOTICE", "UNLICENSE")
SEP = "\n" + "=" * 78 + "\n"
# 原文ファイルを同梱しないクレートの著作権者（上流リポジトリの LICENSE で確認、2026-12-09）
# 原文ファイルを同梱しないが、同じリポジトリの姉妹クレートが同じライセンス原文を同梱している場合
LICENSE_FROM_SIBLING = {
    "alloc-stdlib": "alloc-no-stdlib",  # dropbox/rust-alloc-no-stdlib（BSD-3-Clause）
}
COPYRIGHT_OVERRIDES = {
    "flutter_rust_bridge": "2021 fzyzcjy",
    "flutter_rust_bridge_macros": "2021 fzyzcjy",
}

# Google Maven の third_party_licenses.txt 原文の SHA-256。
# app/android/app/build.gradle.kts および固定 pub パッケージの Gradle 宣言と照合する。
ANDROID_SDK_NOTICES = {
    "com.android.billingclient:billing:9.1.0":
        "c3f2bd185ed538fd885940ed40ea18f7caf7202cbc28ecdff2be9b6f123c0e27",
    "com.google.android.ump:user-messaging-platform:4.0.0":
        "d7e7a8dbcf865af7135608f32a6b807538a9849f6a016236f547677d643bd476",
    "com.google.android.gms:play-services-ads:25.5.0":
        "1f48a0a94b9e47083f6bc95d32c04066ccdde7a0b840128eba057898757c2e75",
    "com.google.android.gms:play-services-mlkit-document-scanner:16.0.0":
        "0cfed99fa21c6a353c16940c0118cb4d352606bb2d9a4715cbca22dd42ee80d9",
    "com.google.android.gms:play-services-mlkit-text-recognition-japanese:16.0.2":
        "27cf9985235fee63f54d87a74674b47de0b5fa03c5afde1118248a211f165235",
}


def download(url: str, attempts: int = 4) -> bytes:
    """Fetches url, retrying transient network errors with backoff (#197)."""
    for attempt in range(1, attempts + 1):
        try:
            with urlopen(url, timeout=30) as response:
                return response.read()
        except OSError:
            if attempt == attempts:
                raise
            time.sleep(2 ** attempt)
    raise AssertionError("unreachable")


def android_sdk_notices(offline: bool) -> str:
    gradle_home = Path(os.environ.get("GRADLE_USER_HOME", Path.home() / ".gradle"))
    cache = gradle_home / "caches/modules-2/files-2.1"
    entries = {}
    for coordinate, expected_hash in ANDROID_SDK_NOTICES.items():
        group, artifact, version = coordinate.split(":")
        filename = f"{artifact}-{version}.aar"
        cached = next((cache / group / artifact / version).glob(f"*/{filename}"), None)
        source = f"https://dl.google.com/dl/android/maven2/{group.replace('.', '/')}/{artifact}/{version}/{filename}"
        try:
            if cached is not None:
                archive = ZipFile(cached)
            elif offline:
                raise OSError(f"{filename} is missing from the Gradle cache")
            else:
                archive = ZipFile(io.BytesIO(download(source)))
            with archive:
                notice = archive.read("third_party_licenses.txt")
            if hashlib.sha256(notice).hexdigest() != expected_hash:
                raise ValueError("third_party_licenses.txt SHA-256 mismatch")
            entries[coordinate] = notice.decode("utf-8")
        except (OSError, BadZipFile, KeyError, ValueError) as error:
            raise SystemExit(f"{coordinate}: {error} ({source})") from error
    return json.dumps(entries, ensure_ascii=False, indent=2) + "\n"


def license_files(crate_dir: Path):
    files = [p for p in sorted(crate_dir.iterdir())
             if p.is_file() and p.name.upper().startswith(LICENSE_NAMES)]
    return files


# アプリが実際にビルドされるターゲット（Android 3 ABI と iOS 実機/シミュレータ）
TARGETS = ("aarch64-linux-android", "armv7-linux-androideabi", "x86_64-linux-android",
           "aarch64-apple-ios", "aarch64-apple-ios-sim")


def rust_text(offline: bool) -> str:
    seen, pkgs = set(), {}
    for target in TARGETS:
        meta = json.loads(subprocess.check_output(
            ["cargo", "metadata", "--format-version", "1", "--locked",
             *(["--offline"] if offline else []),
             "--filter-platform", target,
             "--manifest-path", str(ROOT / "app/rust/Cargo.toml")],
            encoding="utf-8"))
        # 通常依存（normal）だけを辿る: build/dev 依存はアプリに同梱されない
        nodes = {n["id"]: n for n in meta["resolve"]["nodes"]}
        pkgs.update({p["id"]: p for p in meta["packages"]})
        # 同じクレートでもターゲットによって依存先が異なる。
        visited = set()
        stack = [meta["resolve"]["root"]]
        while stack:
            nid = stack.pop()
            if nid in visited:
                continue
            visited.add(nid)
            seen.add(nid)
            for dep in nodes[nid]["deps"]:
                if any(k.get("kind") in (None, "normal") for k in dep["dep_kinds"]):
                    stack.append(dep["pkg"])
    parts = []
    missing = []
    for pid in sorted(seen, key=lambda i: (pkgs[i]["name"], pkgs[i]["version"])):
        p = pkgs[pid]
        if p.get("source") is None:  # 自作クレート（Apache-2.0 本体に含まれる）
            continue
        files = license_files(Path(p["manifest_path"]).parent)
        sibling = LICENSE_FROM_SIBLING.get(p["name"])
        if not files and sibling:
            files = next((license_files(Path(q["manifest_path"]).parent)
                          for q in pkgs.values() if q["name"] == sibling), [])
        head = f"{p['name']} {p['version']}\nLicense: {p.get('license') or p.get('license_file') or 'UNKNOWN'}\n"
        if p.get("repository"):
            head += f"Repository: {p['repository']}\n"
        if not files:
            missing.append(p["name"])
            lic = p.get("license") or ""
            authors = COPYRIGHT_OVERRIDES.get(p["name"]) or ", ".join(p.get("authors") or []) or "the authors"
            body = "(The crate package does not include a license file; standard text follows.)\n"
            if "MIT" in lic:
                mit = (ROOT / "third_party/license-texts/MIT.txt").read_text(encoding="utf-8")
                body += f"\nMIT License\n\nCopyright (c) {authors}\n\n{mit}"
            if "Apache-2.0" in lic:
                body += "\nApache License 2.0: see the Apache License, Version 2.0 text shown in this app.\n"
        else:
            body = "\n".join(f"--- {f.name} ---\n{f.read_text(encoding='utf-8', errors='replace').strip()}\n" for f in files)
        parts.append(head + "\n" + body)
    if missing:
        print("license text not bundled in crate: " + ", ".join(missing), file=sys.stderr)
    parts.append(
        "Noto Sans JP Regular (Sans2.004)\n"
        "License: OFL-1.1\n"
        "Copyright 2014-2021 Adobe (http://www.adobe.com/).\n"
        "Repository: https://github.com/notofonts/noto-cjk\n\n"
        f"--- OFL.txt ---\n{NOTO_LICENSE.read_text(encoding='utf-8').strip()}\n"
    )
    # iOS のアプリに同梱する中国語フォント（app/ios/Runner/CJKFonts、OFL 原文を同じ場所に同梱）
    parts.append(
        "Noto Sans SC Regular / Noto Sans TC Regular (Sans2.004, iOS)\n"
        "License: OFL-1.1\n"
        "Copyright 2014-2021 Adobe (http://www.adobe.com/).\n"
        "Repository: https://github.com/notofonts/noto-cjk\n\n"
        f"--- OFL.txt ---\n{IOS_NOTO_LICENSE.read_text(encoding='utf-8').strip()}\n"
    )
    return SEP.join(parts) + "\n"


def pdfium_text() -> str:
    files = sorted(PDFIUM_SRC.glob("*"))
    if not files:
        raise SystemExit(f"no PDFium license files in {PDFIUM_SRC}")
    head = ("PDFium (chromium/8125, bblanchon/pdfium-binaries, bundled by pdfrx)\n"
            "PDFium itself and the third-party components compiled into it.\n")
    return head + SEP + SEP.join(
        f"{f.stem}\n\n{f.read_text(encoding='utf-8', errors='replace').strip()}\n"
        for f in files if f.name != "README.md") + "\n"


def main() -> int:
    check = "--check" in sys.argv
    offline = "--offline" in sys.argv
    outputs = {
        OUT / "rust.txt": rust_text(offline),
        OUT / "pdfium.txt": pdfium_text(),
        OUT / "android_sdk_notices.json": android_sdk_notices(offline),
        # アプリ本体の LICENSE / NOTICE もアプリ内で表示する
        OUT / "LICENSE.txt": (ROOT / "LICENSE").read_text(encoding="utf-8"),
        OUT / "NOTICE.txt": (ROOT / "NOTICE").read_text(encoding="utf-8"),
    }
    stale = []
    for path, text in outputs.items():
        if check:
            if not path.exists() or path.read_text(encoding="utf-8") != text:
                stale.append(path.name)
        else:
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(text, encoding="utf-8", newline="\n")
    if stale:
        print("stale third-party license files (run tool/gen_third_party_licenses.py): " + ", ".join(stale))
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
