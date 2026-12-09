#!/usr/bin/env python3
"""アプリ識別子（Android applicationId/namespace・Kotlin パッケージ・iOS Bundle ID）を一括変更する。

使い方: python tool/set_app_id.py jp.pdfnoapp.app
ADR-0006: 識別子はストア初回登録前まで変更可能に保つ。登録後は変更しないこと。
"""
import re
import shutil
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent / "app"
GRADLE = ROOT / "android/app/build.gradle.kts"
KOTLIN = ROOT / "android/app/src/main/kotlin"
PBXPROJ = ROOT / "ios/Runner.xcodeproj/project.pbxproj"
ID_RE = re.compile(r"^[a-z][a-z0-9_]*(\.[a-z][a-z0-9_]*)+$")


def main() -> int:
    if len(sys.argv) != 2 or not ID_RE.match(sys.argv[1]):
        print("usage: set_app_id.py <id like jp.example.app> (lowercase, dot separated)")
        return 2
    new = sys.argv[1]
    gradle = GRADLE.read_text(encoding="utf-8")
    m = re.search(r'applicationId = "([^"]+)"', gradle)
    if not m:
        print("applicationId not found")
        return 1
    old = m.group(1)
    gradle = re.sub(r'(namespace|applicationId) = "[^"]+"', lambda g: f'{g.group(1)} = "{new}"', gradle)
    GRADLE.write_text(gradle, encoding="utf-8", newline="\n")

    old_dir, new_dir = KOTLIN.joinpath(*old.split(".")), KOTLIN.joinpath(*new.split("."))
    if old_dir != new_dir and old_dir.is_dir():
        new_dir.mkdir(parents=True, exist_ok=True)
        for f in old_dir.iterdir():
            shutil.move(str(f), new_dir / f.name)
        # 空になった旧ディレクトリを上へ向かって削除
        d = old_dir
        while d != KOTLIN and d.is_dir() and not any(d.iterdir()):
            d.rmdir()
            d = d.parent
    for kt in new_dir.glob("*.kt"):
        src = kt.read_text(encoding="utf-8")
        kt.write_text(re.sub(r"^package \S+", f"package {new}", src, count=1, flags=re.M),
                      encoding="utf-8", newline="\n")

    pbx = PBXPROJ.read_text(encoding="utf-8")
    pbx = re.sub(r"PRODUCT_BUNDLE_IDENTIFIER = [^;.]+(?:\.[^;.]+)*?(\.RunnerTests)?;",
                 lambda g: f"PRODUCT_BUNDLE_IDENTIFIER = {new}{g.group(1) or ''};", pbx)
    PBXPROJ.write_text(pbx, encoding="utf-8", newline="\n")
    print(f"{old} -> {new}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
