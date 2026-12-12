#!/usr/bin/env python3
"""アプリに同梱するサードパーティライセンス一覧を生成する。

- Rust: app/rust の依存（ターゲット: Android/iOS で実際にリンクされうる通常依存）を cargo metadata から列挙し、
  各クレートのライセンス原文ファイルを連結して app/assets/licenses/rust.txt に出力する。
- フォント: Rust に同梱する Noto Sans JP の表示項目を rust.txt に加える。
- PDFium: pdfrx が同梱する PDFium（bblanchon/pdfium-binaries chromium/8125）の licenses/ を
  third_party/pdfium-licenses/ から連結して app/assets/licenses/pdfium.txt に出力する。
- Dart/Flutter パッケージは Flutter の LicenseRegistry が pub パッケージの LICENSE を自動収集するため対象外。

使い方: python tool/gen_third_party_licenses.py [--check] [--offline]
--offline: Cargo のキャッシュのみでメタデータを解決する。
--check: 生成結果が既存の出力ファイルと一致しなければ終了コード 1（CI 用）。
"""
import json
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
OUT = ROOT / "app/assets/licenses"
PDFIUM_SRC = ROOT / "third_party/pdfium-licenses"
NOTO_LICENSE = ROOT / "app/rust/assets/fonts/OFL.txt"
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
    outputs = {
        OUT / "rust.txt": rust_text("--offline" in sys.argv),
        OUT / "pdfium.txt": pdfium_text(),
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
