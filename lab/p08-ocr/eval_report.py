#!/usr/bin/env python3
"""Prepare the OCR evaluation dataset and score extracted platform logs."""
from __future__ import annotations

import argparse
import base64
from collections import Counter
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys


ROOT = Path(__file__).resolve().parent
DATASET_DIR = ROOT / "dataset"
DATASET_OUT = DATASET_DIR / "out"
FETCH_SCRIPT = DATASET_DIR / "fetch_real_scans.py"
GENERATE_SCRIPT = DATASET_DIR / "generate.py"
SCORE_SCRIPT = DATASET_DIR / "score.py"
REAL_SCANS_FILE = DATASET_DIR / "real_scans.json"
IMAGE_SUFFIXES = {".png", ".jpg", ".jpeg", ".tif", ".tiff", ".webp"}


def _count_real_scans_entries() -> int:
    try:
        data = json.loads(REAL_SCANS_FILE.read_text(encoding="utf-8"))
        entries = data.get("entries", [])
        return len(entries) if isinstance(entries, list) else 0
    except (OSError, json.JSONDecodeError, AttributeError):
        return 0


def _summarize_error(output: str) -> str:
    lines = [line.strip() for line in output.splitlines() if line.strip()]
    if not lines:
        return "詳細出力なし"
    tail = " / ".join(lines[-3:])
    return tail if len(tail) <= 300 else tail[:297] + "..."


def _stage_dataset(manifest_path: Path, stage_dir: Path) -> int:
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    samples = manifest.get("samples", [])
    if not isinstance(samples, list):
        raise ValueError("manifest.json の samples は配列にしてください")
    if stage_dir.exists():
        shutil.rmtree(stage_dir)
    stage_dir.mkdir(parents=True, exist_ok=True)
    shutil.copy2(manifest_path, stage_dir / "manifest.json")

    dataset_root = manifest_path.parent
    staged = 0
    for sample in samples:
        rel_image = sample["image"]
        source = dataset_root / rel_image
        if not source.is_file():
            raise FileNotFoundError(f"データセット画像が見つかりません: {source}")
        target = stage_dir / rel_image
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(source, target)
        staged += 1
    return staged


def cmd_prepare(args: argparse.Namespace) -> int:
    out_dir: Path = args.out_dir
    out_dir.mkdir(parents=True, exist_ok=True)

    historical_manifest = DATASET_OUT / "historical_manifest.json"
    if historical_manifest.exists():
        historical_manifest.unlink()

    real_scans_total = _count_real_scans_entries()
    fetch_log_path = out_dir / "fetch_real_scans.log"
    historical_info: dict[str, object]

    if args.skip_fetch:
        fetch_log_path.write_text("fetch_real_scans.py skipped by --skip-fetch\n", encoding="utf-8")
        historical_info = {
            "status": "skipped",
            "label": "未取得（--skip-fetch 指定）",
            "fetched_images": 0,
            "registered_samples": 0,
            "catalog_entries": real_scans_total,
            "exit_code": None,
            "error": None,
        }
    else:
        fetch_proc = subprocess.run(
            [sys.executable, str(FETCH_SCRIPT)],
            capture_output=True,
            text=True,
            encoding="utf-8",
            errors="replace",
        )
        combined_output = (fetch_proc.stdout or "") + (fetch_proc.stderr or "")
        fetch_log_path.write_text(combined_output, encoding="utf-8")
        if combined_output:
            print(combined_output, end="" if combined_output.endswith("\n") else "\n")

        if fetch_proc.returncode != 0:
            if historical_manifest.exists():
                historical_manifest.unlink()
            error_summary = _summarize_error(combined_output)
            warning = (
                f"historical スキャンの取得に失敗したため未取得として続行します "
                f"(exit={fetch_proc.returncode}): {error_summary}"
            )
            if os.environ.get("GITHUB_ACTIONS") == "true":
                print(f"::warning::{warning}")
            else:
                print(f"WARNING: {warning}", file=sys.stderr)
            historical_info = {
                "status": "failed",
                "label": f"未取得（fetch_real_scans.py 終了コード {fetch_proc.returncode}: {error_summary}）",
                "fetched_images": 0,
                "registered_samples": 0,
                "catalog_entries": real_scans_total,
                "exit_code": fetch_proc.returncode,
                "error": error_summary,
            }
        else:
            real_scans_dir = DATASET_OUT / "real_scans"
            fetched_images = (
                sum(
                    1
                    for path in real_scans_dir.iterdir()
                    if path.is_file() and path.suffix.lower() in IMAGE_SUFFIXES
                )
                if real_scans_dir.is_dir()
                else 0
            )
            registered_samples = 0
            if historical_manifest.is_file():
                hist_data = json.loads(historical_manifest.read_text(encoding="utf-8"))
                registered_samples = len(hist_data.get("samples", []))
            if registered_samples > 0:
                status = "ready"
                label = f"{registered_samples} 件取得・採点対象（台帳 {real_scans_total} 件）"
            else:
                status = "no_ground_truth"
                label = (
                    f"画像 {fetched_images}/{real_scans_total} 件取得・SHA-256 検証済み"
                    "（正解テキスト未用意のため採点対象 0 件）"
                )
            historical_info = {
                "status": status,
                "label": label,
                "fetched_images": fetched_images,
                "registered_samples": registered_samples,
                "catalog_entries": real_scans_total,
                "exit_code": 0,
                "error": None,
            }

    gen_proc = subprocess.run(
        [sys.executable, str(GENERATE_SCRIPT)],
        text=True,
        encoding="utf-8",
        errors="replace",
    )
    if gen_proc.returncode != 0:
        print(f"generate.py が失敗しました (exit={gen_proc.returncode})", file=sys.stderr)
        return gen_proc.returncode

    manifest_path = DATASET_OUT / "manifest.json"
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    samples = manifest.get("samples", [])
    counts_by_era = Counter(str(sample.get("era", "unknown")) for sample in samples)

    staged_images = 0
    if args.stage_dir is not None:
        staged_images = _stage_dataset(manifest_path, args.stage_dir)
        print(f"デバイス転送用に {staged_images} 枚をステージング: {args.stage_dir}")

    status_payload = {
        "manifest": str(manifest_path),
        "total_samples": len(samples),
        "counts_by_era": dict(sorted(counts_by_era.items())),
        "staged_images": staged_images,
        "historical": historical_info,
    }
    status_path = out_dir / "dataset-status.json"
    status_path.write_text(
        json.dumps(status_payload, ensure_ascii=False, indent=2) + "\n",
        encoding="utf-8",
    )
    print(f"データセット状態: modern={counts_by_era.get('modern', 0)}, historical={historical_info['label']}")
    return 0


def extract_samples_from_log(
    text: str,
) -> tuple[dict[str, dict[str, str]], list[str], int, list[str]]:
    extracted: dict[str, dict[str, str]] = {}
    decode_errors = 0

    def add_record(record: object, fallback_id: str | None = None) -> bool:
        if not isinstance(record, dict) or "actual" not in record:
            return False
        sample_id = str(record.get("id", fallback_id or ""))
        if not sample_id:
            return False
        entry: dict[str, str] = {"actual": str(record["actual"])}
        for key in ("era", "category"):
            if record.get(key) is not None:
                entry[key] = str(record[key])
        extracted[sample_id] = entry
        return True

    for token in re.findall(r"OCR_POC_SAMPLE ([A-Za-z0-9+/=]+)", text):
        try:
            record = json.loads(base64.b64decode(token).decode("utf-8"))
        except (ValueError, UnicodeDecodeError, json.JSONDecodeError):
            decode_errors += 1
            continue
        if not add_record(record):
            decode_errors += 1

    chunks: dict[str, tuple[int, dict[int, str]]] = {}
    for sample_id, idx_text, total_text, payload in re.findall(
        r"OCR_POC_SAMPLE_CHUNK (\S+) (\d+) (\d+) ([A-Za-z0-9+/=]+)",
        text,
    ):
        index, total = int(idx_text), int(total_text)
        if total < 1 or index >= total:
            decode_errors += 1
            continue
        expected_total, parts = chunks.setdefault(sample_id, (total, {}))
        if total == expected_total:
            parts.setdefault(index, payload)
        else:
            decode_errors += 1

    incomplete_chunks: list[str] = []
    for sample_id, (total, parts) in sorted(chunks.items()):
        if len(parts) != total:
            incomplete_chunks.append(f"{sample_id} ({len(parts)}/{total} chunks)")
            continue
        try:
            joined = "".join(parts[i] for i in range(total))
            record = json.loads(base64.b64decode(joined).decode("utf-8"))
        except (ValueError, UnicodeDecodeError, json.JSONDecodeError):
            incomplete_chunks.append(f"{sample_id} (decode error)")
            continue
        if not add_record(record, sample_id):
            incomplete_chunks.append(f"{sample_id} (invalid record)")

    eval_summaries = re.findall(r"OCR_EVAL_SUMMARY[^\r\n]*", text)
    return extracted, incomplete_chunks, decode_errors, eval_summaries


def cmd_score(args: argparse.Namespace) -> int:
    manifest_path: Path = args.manifest
    log_path: Path = args.log
    results_out: Path = args.results_out

    if not manifest_path.is_file():
        report = (
            f"## OCR 精度評価 — {args.platform}\n\n"
            "> [!WARNING]\n"
            f"> manifest.json が見つかりません: `{manifest_path}`\n"
        )
        if args.summary_out is not None:
            args.summary_out.parent.mkdir(parents=True, exist_ok=True)
            args.summary_out.write_text(report, encoding="utf-8")
        print(report, end="")
        return 1

    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    samples = manifest.get("samples", [])
    expected_ids = [str(sample["id"]) for sample in samples]
    manifest_era_counts = Counter(str(sample.get("era", "unknown")) for sample in samples)

    dataset_status: dict[str, object] = {}
    if args.dataset_status is not None and args.dataset_status.is_file():
        dataset_status = json.loads(args.dataset_status.read_text(encoding="utf-8"))

    lines: list[str] = [f"## OCR 精度評価 — {args.platform}", "", "### データセット状態"]
    lines.append(f"- `modern`: {manifest_era_counts.get('modern', 0)} 件（採点対象）")
    historical_info = dataset_status.get("historical")
    if isinstance(historical_info, dict) and historical_info.get("label"):
        lines.append(f"- `historical`: {historical_info['label']}")
    elif manifest_era_counts.get("historical", 0) > 0:
        lines.append(f"- `historical`: {manifest_era_counts['historical']} 件（採点対象）")
    else:
        lines.append("- `historical`: 未取得（データセット状態ファイルなし・manifest 0 件）")

    failed = False
    if not log_path.is_file():
        lines.extend([
            "",
            f"> [!WARNING]",
            f"> テストログが見つかりません: `{log_path}`",
        ])
        report = "\n".join(lines) + "\n"
        if args.summary_out is not None:
            args.summary_out.parent.mkdir(parents=True, exist_ok=True)
            args.summary_out.write_text(report, encoding="utf-8")
        print(report, end="")
        return 1

    log_text = log_path.read_text(encoding="utf-8", errors="replace")
    extracted, incomplete_chunks, decode_errors, eval_summaries = extract_samples_from_log(log_text)

    results_out.parent.mkdir(parents=True, exist_ok=True)
    results_out.write_text(
        json.dumps(extracted, ensure_ascii=False, indent=2) + "\n",
        encoding="utf-8",
    )

    missing_ids = [sample_id for sample_id in expected_ids if sample_id not in extracted]
    matched_count = len(expected_ids) - len(missing_ids)
    lines.append(
        f"- 認識結果の抽出: {matched_count} / {len(expected_ids)} 件"
        f"（欠落: {len(missing_ids)} 件）"
    )
    if eval_summaries:
        lines.append(f"- テストサマリーログ: `{eval_summaries[-1].strip()}`")

    issues: list[str] = []
    if not expected_ids:
        issues.append("manifest に採点対象サンプルがありません")
    if not extracted:
        issues.append("ログから認識結果を 1 件も抽出できませんでした")
    if missing_ids:
        preview = ", ".join(missing_ids[:15])
        if len(missing_ids) > 15:
            preview += f" ほか {len(missing_ids) - 15} 件"
        issues.append(f"結果欠落 ({len(missing_ids)} 件): {preview}")
    if incomplete_chunks:
        issues.append("チャンク破損/欠落: " + ", ".join(incomplete_chunks[:10]))
    if decode_errors:
        issues.append(f"ログのデコード失敗: {decode_errors} 件")

    if issues:
        failed = True
        lines.append("")
        lines.append("> [!WARNING]")
        for issue in issues:
            lines.append(f"> - {issue}")

    if extracted:
        score_proc = subprocess.run(
            [
                sys.executable,
                str(SCORE_SCRIPT),
                str(results_out),
                "--manifest",
                str(manifest_path),
            ],
            capture_output=True,
            text=True,
            encoding="utf-8",
            errors="replace",
        )
        if score_proc.stdout.strip():
            lines.append("")
            lines.append(score_proc.stdout.rstrip())
        if score_proc.stderr.strip():
            lines.append("")
            lines.append(f"score.py stderr: `{score_proc.stderr.strip()}`")
        if score_proc.returncode != 0:
            failed = True
            lines.append("")
            lines.append(f"> [!WARNING]")
            lines.append(f"> score.py が終了コード {score_proc.returncode} で失敗しました。")

    lines.extend([
        "",
        "※ 合格基準による自動判定は行っていません（計測目的）。認識処理の失敗・クラッシュ・結果欠落のみ失敗扱いです。",
    ])

    report = "\n".join(lines) + "\n"
    if args.summary_out is not None:
        args.summary_out.parent.mkdir(parents=True, exist_ok=True)
        args.summary_out.write_text(report, encoding="utf-8")
    print(report, end="")
    return 1 if failed else 0


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    subparsers = parser.add_subparsers(dest="command", required=True)

    prepare_parser = subparsers.add_parser("prepare", help="データセットを生成・取得し状態を記録する")
    prepare_parser.add_argument("--out-dir", type=Path, required=True, help="状態・ログ出力先")
    prepare_parser.add_argument("--stage-dir", type=Path, help="デバイス転送用の最小データセット出力先")
    prepare_parser.add_argument("--skip-fetch", action="store_true", help="fetch_real_scans.py をスキップ")
    prepare_parser.set_defaults(func=cmd_prepare)

    score_parser = subparsers.add_parser("score", help="ログから結果を抽出し score.py で採点する")
    score_parser.add_argument("--platform", required=True, help="見出しに表示するプラットフォーム名")
    score_parser.add_argument("--log", type=Path, required=True, help="認識ログファイル")
    score_parser.add_argument(
        "--manifest",
        type=Path,
        default=DATASET_OUT / "manifest.json",
        help="生成済み manifest.json",
    )
    score_parser.add_argument("--dataset-status", type=Path, help="prepare が出力した dataset-status.json")
    score_parser.add_argument("--results-out", type=Path, required=True, help="抽出した結果 JSON の保存先")
    score_parser.add_argument("--summary-out", type=Path, help="Markdown サマリーの保存先")
    score_parser.set_defaults(func=cmd_score)

    args = parser.parse_args()
    return args.func(args)


if __name__ == "__main__":
    raise SystemExit(main())
