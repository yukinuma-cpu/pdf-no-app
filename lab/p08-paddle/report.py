"""Run the existing scorer on the whole manifest and on each era/category slice."""

import csv
import json
from pathlib import Path
from statistics import median
import subprocess
import sys
from tempfile import TemporaryDirectory


def main():
    manifest, results, output = map(Path, sys.argv[1:])
    samples = json.loads(manifest.read_text(encoding="utf-8"))["samples"]
    records = json.loads(results.read_text(encoding="utf-8"))
    by_id = {record["id"]: record for record in records}
    expected = {sample["id"]: sample for sample in samples}
    if len(by_id) != len(records) or len(expected) != len(samples) or by_id.keys() != expected.keys():
        raise ValueError("Recognition result IDs must cover the manifest exactly once")
    for sample_id, record in by_id.items():
        sample = expected[sample_id]
        if (record["era"], record["category"]) != (sample["era"], sample["category"]):
            raise ValueError(f"Manifest metadata mismatch for {sample_id}")
    if {sample["era"] for sample in samples} != {"modern", "historical"}:
        raise ValueError("Both modern and historical data must be present")

    with (output / "timings.csv").open("w", encoding="utf-8", newline="") as file:
        fields = ("id", "era", "category", "elapsed_ms")
        writer = csv.DictWriter(file, fieldnames=fields, extrasaction="ignore")
        writer.writeheader()
        writer.writerows(records)

    scorer = Path(__file__).resolve().parents[1] / "p08-ocr" / "dataset" / "score.py"

    def score(input_manifest, input_results):
        return subprocess.check_output(
            [sys.executable, "-X", "utf8", str(scorer), str(input_results), "--manifest", str(input_manifest)],
            encoding="utf-8",
        )

    print("## Dataset scores\n")
    full_report = score(manifest, results)
    print("\n".join(line for line in full_report.splitlines() if not line.startswith("[")))
    print("\n## Reading order and exact matches by era\n")
    print("| era | Existing scorer output |\n| --- | --- |")
    for line in full_report.splitlines():
        if line.startswith("["):
            era, metric = line[1:].split("] ", 1)
            print(f"| {era} | {metric} |")
    print("\n## Timing by era\n")
    print("| era | Images | Median ms | Max ms |\n| --- | ---: | ---: | ---: |")
    for era in sorted({sample["era"] for sample in samples}):
        times = [record["elapsed_ms"] for record in records if record["era"] == era]
        print(f"| {era} | {len(times)} | {median(times):.1f} | {max(times):.1f} |")

    print("\n## Reading order and exact matches by era and category\n")
    print("| era | Category | Existing scorer output |\n| --- | --- | --- |")
    # Resolve reference paths before invoking the scorer on temporary subsets.
    with TemporaryDirectory(dir=manifest.parent) as directory:
        subset = Path(directory)
        subset_manifest = subset / "manifest.json"
        subset_results = subset / "results.json"
        groups = sorted({(sample["era"], sample["category"]) for sample in samples})
        for era, category in groups:
            group = [sample for sample in samples if (sample["era"], sample["category"]) == (era, category)]
            relocated = [{**sample, "ground_truth": str((manifest.parent / sample["ground_truth"]).resolve())} for sample in group]
            subset_manifest.write_text(json.dumps({"samples": relocated}), encoding="utf-8")
            subset_results.write_text(json.dumps([by_id[sample["id"]] for sample in group]), encoding="utf-8")
            metrics = [line.split("] ", 1)[1] for line in score(subset_manifest, subset_results).splitlines() if line.startswith(f"[{era}] ")]
            print(f"| {era} | {category} | {' / '.join(metrics) or 'n/a'} |")


if __name__ == "__main__":
    main()
