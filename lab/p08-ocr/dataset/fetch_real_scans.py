#!/usr/bin/env python3
"""Fetch explicitly curated real-scan entries after verifying their SHA-256."""
from __future__ import annotations

import hashlib
import json
import os
from pathlib import Path
import re
import sys
from urllib.error import URLError
from urllib.parse import urlparse
from urllib.request import urlopen


ROOT = Path(__file__).resolve().parent
ENTRIES_FILE = ROOT / "real_scans.json"
OUT = ROOT / "out" / "real_scans"
GROUND_TRUTH_DIR = ROOT / "ground_truth"
MAX_BYTES = 100 * 1024 * 1024
ALLOWED_SUFFIXES = {".png", ".jpg", ".jpeg", ".tif", ".tiff", ".webp"}


def main() -> int:
    try:
        entries = json.loads(ENTRIES_FILE.read_text(encoding="utf-8")).get("entries", [])
    except (OSError, json.JSONDecodeError, AttributeError) as error:
        print(f"実スキャン台帳を読み込めません: {error}", file=sys.stderr)
        return 2
    if not isinstance(entries, list):
        raise ValueError("real_scans.json の entries は配列にしてください")
    if not entries:
        print("real_scans.json に取得対象がないため、何もしません。")
        return 0

    OUT.mkdir(parents=True, exist_ok=True)
    samples = []
    skipped = 0
    for entry in entries:
        if not isinstance(entry, dict):
            raise ValueError("entries の各要素はオブジェクトにしてください")
        sample_id = str(entry.get("id", ""))
        url = str(entry.get("url", ""))
        digest = str(entry.get("sha256", "")).lower()
        suffix = Path(urlparse(url).path).suffix.lower()
        if not re.fullmatch(r"[A-Za-z0-9_-]+", sample_id):
            raise ValueError(f"不正な id: {sample_id!r}")
        if urlparse(url).scheme != "https" or suffix not in ALLOWED_SUFFIXES:
            raise ValueError(f"{sample_id}: HTTPS の PNG/JPEG/TIFF/WebP URL が必要です")
        if not re.fullmatch(r"[0-9a-f]{64}", digest):
            raise ValueError(f"{sample_id}: sha256 は64桁の16進数で指定してください")
        for required in ("category", "license", "source", "ground_truth_method", "writing_direction"):
            if not entry.get(required):
                raise ValueError(f"{sample_id}: {required} を記録してください")

        try:
            with urlopen(url, timeout=30) as response:
                if urlparse(response.geturl()).scheme != "https":
                    raise ValueError(f"{sample_id}: HTTPS 以外へリダイレクトされました")
                payload = response.read(MAX_BYTES + 1)
        except (OSError, URLError) as error:
            raise RuntimeError(f"{sample_id}: ダウンロード失敗: {error}") from error
        if len(payload) > MAX_BYTES:
            raise ValueError(f"{sample_id}: {MAX_BYTES} bytes を超えています")
        actual = hashlib.sha256(payload).hexdigest()
        if actual != digest:
            raise ValueError(f"{sample_id}: SHA-256 不一致（expected {digest}, got {actual}）")

        destination = OUT / f"{sample_id}{suffix}"
        temporary = destination.with_suffix(destination.suffix + ".tmp")
        temporary.write_bytes(payload)
        temporary.replace(destination)
        print(f"{sample_id}: SHA-256 検証済み -> {destination}")
        ground_truth = GROUND_TRUTH_DIR / f"{sample_id}.txt"
        if ground_truth.is_file():
            samples.append({
                **entry,
                "era": "historical",
                "image": destination.relative_to(OUT.parent).as_posix(),
                "ground_truth": Path(os.path.relpath(ground_truth, OUT.parent)).as_posix(),
            })
        else:
            skipped += 1
            print(f"{sample_id}: 正解テキストなし（{ground_truth}）のため採点対象外")
    (OUT.parent / "historical_manifest.json").write_text(
        json.dumps({"samples": samples}, ensure_ascii=False, indent=2) + "\n",
        encoding="utf-8",
    )
    print(f"historical_manifest.json 登録: {len(samples)} 件 / 採点対象外（正解未配置）: {skipped} 件")
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except (ValueError, RuntimeError) as error:
        print(error, file=sys.stderr)
        raise SystemExit(2)
