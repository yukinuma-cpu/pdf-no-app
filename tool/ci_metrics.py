#!/usr/bin/env python3
"""CI の所要時間・失敗率・再実行・消費時間を期間で比較する（ADR-0010 の効果確認用）。

使い方: python tool/ci_metrics.py <境界の ISO 日時> [--limit N]
  境界より前を「改善前」、以後を「改善後」として集計する。gh CLI が必要。

集計の定義:
- wall: 実行（run）の作成から更新までの時間。成功した run のみ。
- 消費時間: 各ジョブの開始〜完了の合計（分）。macOS と Linux/Windows を分けて出す。
- 失敗率: 完了した run のうち failure の割合（cancelled は除く）。
- 再実行: run_attempt > 1 の run 数。
- 重複: 同じコミット・同じワークフローで push と pull_request の両方が走った数。
"""
import collections
import datetime as dt
import json
import subprocess
import sys

REPO = "yukinuma-cpu/pdf-no-app"


def gh(*args):
    return json.loads(subprocess.check_output(["gh", *args, "-R", REPO], encoding="utf-8"))


def ts(value):
    return dt.datetime.fromisoformat(value.replace("Z", "+00:00"))


def summarize(runs, label):
    print(f"\n## {label}（run {len(runs)} 件）")
    if not runs:
        return
    by_wf = collections.defaultdict(list)
    for run in runs:
        by_wf[run["workflowName"]].append(run)
    shas = collections.defaultdict(set)
    for run in runs:
        shas[(run["workflowName"], run["headSha"])].add(run["event"])
    duplicates = sum(1 for events in shas.values() if {"push", "pull_request"} <= events)
    print(f"- push と PR の重複コミット: {duplicates}")
    print(f"- 再実行（attempt>1）: {sum(1 for r in runs if r['attempt'] > 1)}")
    print("| workflow | 件数 | 成功 | 失敗 | 取消 | 失敗率 | wall 中央値(分) | wall p90(分) |")
    print("|---|---|---|---|---|---|---|---|")
    for name, items in sorted(by_wf.items()):
        count = collections.Counter(r["conclusion"] for r in items)
        done = count["success"] + count["failure"]
        walls = sorted(
            (ts(r["updatedAt"]) - ts(r["createdAt"])).total_seconds() / 60
            for r in items
            if r["conclusion"] == "success"
        )
        median = walls[len(walls) // 2] if walls else 0
        p90 = walls[int(len(walls) * 0.9)] if walls else 0
        rate = count["failure"] / done if done else 0
        print(
            f"| {name} | {len(items)} | {count['success']} | {count['failure']} | "
            f"{count['cancelled']} | {rate:.0%} | {median:.1f} | {p90:.1f} |"
        )
    minutes = collections.Counter()
    for run in runs:
        if run["workflowName"] != "flutter-app":
            continue
        jobs = gh("run", "view", str(run["databaseId"]), "--json", "jobs")["jobs"]
        for job in jobs:
            if job.get("startedAt") and job.get("completedAt") and job["completedAt"] > job["startedAt"]:
                kind = "macOS" if job["name"].startswith("ios") else "Linux"
                minutes[kind] += (ts(job["completedAt"]) - ts(job["startedAt"])).total_seconds() / 60
    flutter_runs = len(by_wf.get("flutter-app", []))
    if flutter_runs:
        print(
            f"- flutter-app のジョブ消費時間: macOS {minutes['macOS']:.0f} 分、Linux {minutes['Linux']:.0f} 分"
            f"（1 run あたり macOS {minutes['macOS'] / flutter_runs:.1f} 分、Linux {minutes['Linux'] / flutter_runs:.1f} 分）"
        )


def main():
    if len(sys.argv) < 2:
        print(__doc__)
        return 2
    boundary = ts(sys.argv[1])
    limit = sys.argv[sys.argv.index("--limit") + 1] if "--limit" in sys.argv else "300"
    runs = gh(
        "run", "list", "--limit", limit, "--json",
        "databaseId,workflowName,event,headSha,conclusion,createdAt,updatedAt,attempt",
    )
    runs = [r for r in runs if r["conclusion"]]
    summarize([r for r in runs if ts(r["createdAt"]) < boundary], "改善前")
    summarize([r for r in runs if ts(r["createdAt"]) >= boundary], "改善後")
    return 0


if __name__ == "__main__":
    sys.exit(main())
