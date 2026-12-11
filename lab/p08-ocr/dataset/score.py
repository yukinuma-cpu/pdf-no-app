#!/usr/bin/env python3
"""Score engine-independent OCR results against the generated reference set."""
from __future__ import annotations

import argparse
import base64
from collections import Counter, defaultdict
from collections.abc import Iterable
import json
from pathlib import Path
import re
from statistics import mean, median
import sys
import unicodedata


ROOT = Path(__file__).resolve().parent
DEFAULT_MANIFEST = ROOT / "out" / "manifest.json"
HSPACE = r"[^\S\r\n]"
YEN_DIGITS = rf"(?:[0-9]{{1,3}}(?:{HSPACE}*,{HSPACE}*[0-9]{{3}})+|[0-9]+)"
NUMBER = rf"[0-9]+(?:{HSPACE}*[,.]{HSPACE}*[0-9]+)*"
AMOUNT = re.compile(
    rf"¥{HSPACE}*(?P<prefix>{NUMBER})(?:{HSPACE}*円)?"
    rf"|(?<![0-9,.¥+\-/])(?P<suffix>{NUMBER}){HSPACE}*円"
)
BAG_METRICS = ("bag_recall", "bag_precision", "bag_f1", "order_gap")
BAG_HEADER = " | ".join(BAG_METRICS)
BAG_DIVIDER = " | ".join(["---:"] * len(BAG_METRICS))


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


def bag_metrics(expected: str, actual: str, normalized_cer: float) -> dict[str, float]:
    expected = "".join(expected.split())
    actual = "".join(actual.split())
    common = sum((Counter(expected) & Counter(actual)).values())
    total_chars = len(expected) + len(actual)
    f1 = 2 * common / total_chars if total_chars else 1.0
    return {
        "bag_recall": common / len(expected) if expected else float(not actual),
        "bag_precision": common / len(actual) if actual else float(not expected),
        "bag_f1": f1,
        "order_gap": max(0.0, normalized_cer - (1 - f1)),
    }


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
                    for key in ("actual", "expected", "category", "scenario", "era")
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
                            for key in ("expected", "category", "scenario", "era")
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
                            for key in ("expected", "category", "scenario", "era")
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


def era_of(record: dict) -> str:
    era = record.get("era")
    return era if era in ("historical", "modern") else "unknown"


def exclude_lines(text: str, exclusions: list[str]) -> str:
    if not exclusions:
        return text
    remaining = Counter(map(normalized, exclusions))
    lines = []
    for line in text.split("\n"):
        key = normalized(line)
        if remaining[key]:
            remaining[key] -= 1
        else:
            lines.append(line)
    return "\n".join(lines)


def exact_matches(category: str, expected: str, actual: str, sample: dict) -> tuple[int, int]:
    if category == "receipt":
        def amounts(text: str) -> Counter[str]:
            matches = AMOUNT.finditer(unicodedata.normalize("NFKC", text))
            tokens = (match["prefix"] or match["suffix"] for match in matches)
            return Counter(
                re.sub(r"[^0-9]", "", token)
                for token in tokens if re.fullmatch(YEN_DIGITS, token)
            )

        reference, recognized = amounts(expected), amounts(actual)
    else:
        def cells(values: Iterable[str]) -> Counter[str]:
            return Counter(normalized(value) for value in values if value.strip())

        def fragments(text: str) -> list[str]:
            return [cell for line in text.splitlines() for cell in line.split("\t")]

        rows = sample.get("cells")
        reference = cells(fragments(expected) if rows is None else (cell for row in rows for cell in row))
        recognized = cells(fragments(actual))
    return sum((reference & recognized).values()), max(reference.total(), recognized.total())


def print_sample_summary(entries: list[dict | None]) -> str:
    scored = [entry for entry in entries if entry is not None]
    rates = [entry["cer"] for entry in scored]
    count = len(entries)
    average = format_percent(mean(rates) if rates else None)
    midpoint = format_percent(median(rates) if rates else None)
    return f"{count} | {count - len(rates)} | {average} | {midpoint} | {mean_bag_columns(scored)}"


def mean_bag_columns(entries: list[dict]) -> str:
    return " | ".join(
        format_percent(mean(entry[key] for entry in entries) if entries else None)
        for key in BAG_METRICS
    )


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

    by_group: dict[tuple[str, str], list[dict | None]] = defaultdict(list)
    by_era: dict[str, list[dict | None]] = defaultdict(list)
    order_scores: dict[str, list[tuple[float, float]]] = defaultdict(list)
    exact_scores: dict[tuple[str, str], list[tuple[int, int]]] = defaultdict(list)
    sample_by_id = {str(sample["id"]): sample for sample in samples}
    image_scores: list[tuple[str, str, str, dict]] = []

    def add_text_score(
        sample_id: str, era: str, category: str, expected: str, actual: str, sample: dict,
    ) -> None:
        normalized_expected, normalized_actual = normalized(expected), normalized(actual)
        norm_errors = edit_distance(normalized_expected, normalized_actual)
        norm_chars = len(normalized_expected)
        score = {
            "raw_errors": edit_distance(expected, actual),
            "raw_chars": len(expected),
            "norm_errors": norm_errors,
            "norm_chars": norm_chars,
            "cer": norm_errors / norm_chars if norm_chars else float(bool(normalized_actual)),
        }
        score.update(bag_metrics(expected, actual, score["cer"]))
        image_scores.append((sample_id, era, category, score))
        by_group[era, category].append(score)
        by_era[era].append(score)
        if category == "multicolumn" or sample.get("writing_direction") == "vertical-rtl":
            divisor = max(norm_chars, len(normalized_actual), 1)
            order_scores[era].append((norm_errors / divisor, line_lcs_ratio(expected, actual)))
        if category in ("table", "receipt", "form"):
            exact_scores[era, category].append(exact_matches(category, expected, actual, sample))

    for sample in samples:
        sample_id = str(sample["id"])
        category = str(sample["category"])
        if sample_id not in results:
            era = era_of(sample)
            by_group[era, category].append(None)
            by_era[era].append(None)
            continue
        expected = (args.manifest.parent / sample["ground_truth"]).read_text(encoding="utf-8").rstrip("\n")
        record = results[sample_id]
        exclusions = sample.get("excluded_lines", [])
        actual = exclude_lines(record["actual"], exclusions)
        add_text_score(sample_id, era_of(record), category, expected, actual, sample)

    for sample_id, record in results.items():
        if sample_id not in sample_by_id and "expected" in record:
            category = record.get("category", record.get("scenario", "report-log"))
            add_text_score(sample_id, era_of(record), category, record["expected"], record["actual"], {})

    print(f"| カテゴリ | era | 採点数 | 未提出数 | CER raw | CER NFKC・空白除去 | {BAG_HEADER} |")
    print(f"| --- | --- | ---: | ---: | ---: | ---: | {BAG_DIVIDER} |")
    for era, category in sorted(by_group, key=lambda group: (group[1], group[0])):
        group = by_group[era, category]
        entries = [entry for entry in group if entry is not None]
        missing = len(group) - len(entries)
        raw_chars = sum(entry["raw_chars"] for entry in entries)
        norm_chars = sum(entry["norm_chars"] for entry in entries)
        raw_rate = sum(entry["raw_errors"] for entry in entries) / raw_chars if raw_chars else None
        norm_rate = sum(entry["norm_errors"] for entry in entries) / norm_chars if norm_chars else None
        print(
            f"| {category} | {era} | {len(entries)} | {missing} | {format_percent(raw_rate)} | "
            f"{format_percent(norm_rate)} | {mean_bag_columns(entries)} |"
        )

    print(f"\n| era | サンプル数 | 未提出数 | 平均 CER | 中央値 CER | {BAG_HEADER} |")
    print(f"| --- | ---: | ---: | ---: | ---: | {BAG_DIVIDER} |")
    for era, group in sorted(by_era.items()):
        print(f"| {era} | {print_sample_summary(group)} |")

    print(f"\n| era | カテゴリ | サンプル数 | 未提出数 | 平均 CER | 中央値 CER | {BAG_HEADER} |")
    print(f"| --- | --- | ---: | ---: | ---: | ---: | {BAG_DIVIDER} |")
    for (era, category), group in sorted(by_group.items()):
        print(f"| {era} | {category} | {print_sample_summary(group)} |")

    for era, scores in sorted(order_scores.items()):
        distance = mean(item[0] for item in scores)
        lcs = mean(item[1] for item in scores)
        print(f"\n[{era}] 読み順（縦書き・段組み）: 正規化編集距離 {distance:.1%}（小さいほど良い） / 行単位 LCS {lcs:.1%}（大きいほど良い）")
    labels = {"table": "表のセル", "form": "申込書のセル", "receipt": "レシート金額"}
    for (era, category), scores in sorted(exact_scores.items()):
        matches = sum(item[0] for item in scores)
        total = sum(item[1] for item in scores)
        if total:
            print(f"[{era}] {labels[category]}完全一致率: {matches}/{total} = {matches / total:.1%}")
    print("\nbag 指標は空白を除去した文字で算出。集計表の新指標は採点済み画像の単純平均。")
    print("order_gap は正規化 CER と bag_f1 から算出する読み順の参考値。")
    print(f"\n| 画像 ID | era | カテゴリ | CER NFKC・空白除去 | {BAG_HEADER} |")
    print(f"| --- | --- | --- | ---: | {BAG_DIVIDER} |")
    for sample_id, era, category, score in image_scores:
        values = " | ".join(format_percent(score[key]) for key in BAG_METRICS)
        print(f"| {sample_id} | {era} | {category} | {format_percent(score['cer'])} | {values} |")
    unknown = sorted(sample_id for sample_id in set(results) - sample_by_id.keys() if "expected" not in results[sample_id])
    if unknown:
        print("manifest にない ID（採点対象外）: " + ", ".join(unknown))
    if not results:
        print("認識結果がありませんでした。", file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
