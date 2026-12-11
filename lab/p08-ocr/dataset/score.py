#!/usr/bin/env python3
"""Score engine-independent OCR results against the generated reference set."""
from __future__ import annotations

import argparse
import base64
import json
from pathlib import Path
import re
import sys
import unicodedata


ROOT = Path(__file__).resolve().parent
DEFAULT_MANIFEST = ROOT / "out" / "manifest.json"


def edit_distance(left: str, right: str) -> int:
    previous = list(range(len(right) + 1))
    for row, left_char in enumerate(left, 1):
        current = [row]
        for column, right_char in enumerate(right, 1):
            current.append(min(
                current[-1] + 1,
                previous[column] + 1,
                previous[column - 1] + (left_char != right_char),
            ))
        previous = current
    return previous[-1]


def normalized(text: str) -> str:
    return "".join(unicodedata.normalize("NFKC", text).split())


def cer(expected: str, actual: str) -> float:
    if not expected:
        return 0.0 if not actual else 1.0
    return edit_distance(expected, actual) / len(expected)


def parse_log(text: str) -> dict[str, dict[str, str]]:
    primary: dict[str, dict[str, str]] = {}
    baseline: dict[str, dict[str, str]] = {}
    for tag in ("OCR_POC_SAMPLE", "OCR_POC_BASELINE_SAMPLE"):
        target = primary if tag == "OCR_POC_SAMPLE" else baseline

        def add_record(record: object, fallback_id: str | None = None) -> None:
            if not isinstance(record, dict) or "actual" not in record:
                return
            sample_id = str(record.get("id", fallback_id or ""))
            if sample_id:
                target[sample_id] = {
                    key: str(record[key])
                    for key in ("actual", "expected", "category", "scenario")
                    if record.get(key) is not None
                }

        for token in re.findall(rf"{tag} ([A-Za-z0-9+/=]+)", text):
            try:
                add_record(json.loads(base64.b64decode(token).decode("utf-8")))
            except (ValueError, UnicodeDecodeError, json.JSONDecodeError):
                continue

        chunks: dict[str, tuple[int, dict[int, str]]] = {}
        for sample_id, idx_text, total_text, payload in re.findall(
            rf"{tag}_CHUNK (\S+) (\d+) (\d+) ([A-Za-z0-9+/=]+)", text
        ):
            index, total = int(idx_text), int(total_text)
            if total < 1 or index >= total:
                continue
            expected_total, parts = chunks.setdefault(sample_id, (total, {}))
            if total == expected_total:
                parts.setdefault(index, payload)
        for sample_id, (total, parts) in chunks.items():
            if len(parts) != total:
                continue
            try:
                record = json.loads(base64.b64decode("".join(parts[i] for i in range(total))).decode("utf-8"))
            except (ValueError, UnicodeDecodeError, json.JSONDecodeError):
                continue
            add_record(record, sample_id)
    return primary or baseline


def read_results(path: Path) -> dict[str, dict[str, str]]:
    text = path.read_text(encoding="utf-8", errors="replace")
    try:
        data = json.loads(text)
    except json.JSONDecodeError:
        return parse_log(text)

    if isinstance(data, dict) and isinstance(data.get("samples"), list):
        data = data["samples"]
    if isinstance(data, list):
        results = {}
        for record in data:
            if isinstance(record, dict) and record.get("id") is not None:
                value = record.get("actual", record.get("text"))
                if value is not None:
                    results[str(record["id"])] = {
                        "actual": str(value),
                        **{
                            key: str(record[key])
                            for key in ("expected", "category", "scenario")
                            if record.get(key) is not None
                        },
                    }
        return results
    if isinstance(data, dict):
        results = {}
        for sample_id, value in data.items():
            if isinstance(value, str):
                results[str(sample_id)] = {"actual": value}
            elif isinstance(value, dict):
                text_value = value.get("actual", value.get("text"))
                if text_value is not None:
                    results[str(sample_id)] = {
                        "actual": str(text_value),
                        **{
                            key: str(value[key])
                            for key in ("expected", "category", "scenario")
                            if value.get(key) is not None
                        },
                    }
        return results
    raise ValueError("JSON は id→テキストのオブジェクト、または samples 配列にしてください")


def line_lcs_ratio(expected: str, actual: str) -> float:
    left = [normalized(line) for line in expected.splitlines() if normalized(line)]
    right = [normalized(line) for line in actual.splitlines() if normalized(line)]
    if not left:
        return 1.0 if not right else 0.0
    previous = [0] * (len(right) + 1)
    for left_line in left:
        current = [0]
        for index, right_line in enumerate(right, 1):
            current.append(
                previous[index - 1] + 1
                if left_line == right_line
                else max(previous[index], current[-1])
            )
        previous = current
    return previous[-1] / max(len(left), len(right), 1)


def format_percent(value: float | None) -> str:
    return "n/a" if value is None else f"{value:.1%}"


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("results", type=Path, help="認識 JSON または OCR_POC_SAMPLE を含むログ")
    parser.add_argument("--manifest", type=Path, default=DEFAULT_MANIFEST, help="生成済み manifest.json")
    args = parser.parse_args()
    try:
        manifest = json.loads(args.manifest.read_text(encoding="utf-8"))
        samples = manifest["samples"]
        results = read_results(args.results)
    except (OSError, KeyError, TypeError, json.JSONDecodeError, ValueError) as error:
        print(f"採点データを読み込めません: {error}", file=sys.stderr)
        return 2

    by_category: dict[str, list[dict]] = {}
    order_scores: list[tuple[float, float]] = []
    table_matches = table_total = 0
    known_ids = {str(sample["id"]) for sample in samples}
    sample_by_id = {str(sample["id"]): sample for sample in samples}

    def add_text_score(category: str, expected: str, actual: str) -> None:
        normalized_expected, normalized_actual = normalized(expected), normalized(actual)
        by_category.setdefault(category, []).append(
            {
                "raw_errors": edit_distance(expected, actual),
                "raw_chars": len(expected),
                "norm_errors": edit_distance(normalized_expected, normalized_actual),
                "norm_chars": len(normalized_expected),
            }
        )

    for sample in samples:
        sample_id = str(sample["id"])
        if sample_id not in results:
            continue
        expected = (args.manifest.parent / sample["ground_truth"]).read_text(encoding="utf-8").rstrip("\n")
        actual = results[sample_id]["actual"]
        add_text_score(str(sample["category"]), expected, actual)
        normalized_expected, normalized_actual = normalized(expected), normalized(actual)
        if sample["category"] == "multicolumn" or sample["writing_direction"] == "vertical-rtl":
            divisor = max(len(normalized_expected), len(normalized_actual), 1)
            order_scores.append(
                (edit_distance(normalized_expected, normalized_actual) / divisor, line_lcs_ratio(expected, actual))
            )
        if sample["category"] == "table":
            expected_cells = [cell for line in expected.splitlines() for cell in line.split("\t")]
            actual_cells = [cell for line in actual.splitlines() for cell in line.split("\t")]
            table_total += max(len(expected_cells), len(actual_cells))
            table_matches += sum(
                index < len(actual_cells) and expected_cell == actual_cells[index]
                for index, expected_cell in enumerate(expected_cells)
            )

    for sample_id, record in results.items():
        if sample_id not in sample_by_id and "expected" in record:
            category = record.get("category", record.get("scenario", "report-log"))
            add_text_score(category, record["expected"], record["actual"])

    print("| カテゴリ | 採点数 | 未入力 | CER raw | CER NFKC・空白除去 |")
    print("| --- | ---: | ---: | ---: | ---: |")
    categories = {str(sample["category"]) for sample in samples} | set(by_category)
    for category in sorted(categories):
        entries = by_category.get(category, [])
        category_ids = [str(sample["id"]) for sample in samples if sample["category"] == category]
        missing = max(0, len(category_ids) - len(entries))
        raw_chars = sum(entry["raw_chars"] for entry in entries)
        norm_chars = sum(entry["norm_chars"] for entry in entries)
        raw_rate = sum(entry["raw_errors"] for entry in entries) / raw_chars if raw_chars else None
        norm_rate = sum(entry["norm_errors"] for entry in entries) / norm_chars if norm_chars else None
        print(f"| {category} | {len(entries)} | {missing} | {format_percent(raw_rate)} | {format_percent(norm_rate)} |")

    if order_scores:
        distance = sum(item[0] for item in order_scores) / len(order_scores)
        lcs = sum(item[1] for item in order_scores) / len(order_scores)
        print(f"\n読み順（縦書き・段組み）: 正規化編集距離 {distance:.1%}（小さいほど良い） / 行単位 LCS {lcs:.1%}（大きいほど良い）")
    if table_total:
        print(f"表のセル完全一致率: {table_matches}/{table_total} = {table_matches / table_total:.1%}")
    unknown = sorted(sample_id for sample_id in set(results) - known_ids if "expected" not in results[sample_id])
    if unknown:
        print("manifest にない ID（採点対象外）: " + ", ".join(unknown))
    if not results:
        print("認識結果がありませんでした。", file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
