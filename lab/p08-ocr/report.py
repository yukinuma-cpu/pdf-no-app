"""Produce CER and emulator traffic reports for the OCR PoC."""
import argparse
import base64
from collections import defaultdict
import csv
import json
from pathlib import Path
import re
import subprocess
import unicodedata


def normalize(text):
    return "".join(unicodedata.normalize("NFKC", text).split())


def cer(expected, actual):
    previous = list(range(len(actual) + 1))
    for row, reference_char in enumerate(expected, 1):
        current = [row]
        for column, recognized_char in enumerate(actual, 1):
            current.append(min(
                current[-1] + 1,
                previous[column] + 1,
                previous[column - 1] + (reference_char != recognized_char),
            ))
        previous = current
    return previous[-1] / len(expected)


def accuracy(log):
    expected_ids = {"regular", "bold", "small"}
    scores = {}
    print("| 合成画像 | Raw CER | NFKC・空白除去 CER |")
    print("| --- | ---: | ---: |")
    for token in re.findall(
        r"OCR_POC_SAMPLE ([A-Za-z0-9+/=]+)", log.read_text(encoding="utf-8", errors="replace")
    ):
        sample = json.loads(base64.b64decode(token))
        expected, actual = sample["expected"], sample["actual"]
        raw = cer(expected, actual)
        normalized = cer(normalize(expected), normalize(actual))
        scores[sample["id"]] = normalized
        print(f"| {sample['id']} | {raw:.1%} | {normalized:.1%} |")
    missing = expected_ids - scores.keys()
    if missing:
        print("\n未計測: " + ", ".join(sorted(missing)))
    print("\n暫定合格基準: 各画像の正規化 CER が 25% 以下。")
    return int(bool(missing) or any(score > 0.25 for score in scores.values()))


def traffic(directory):
    addresses = json.loads((directory / "interfaces.json").read_text())
    sources = sorted({
        ("ip" if address["family"] == "inet" else "ipv6", address["local"])
        for interface in addresses
        for address in interface.get("addr_info", [])
        if address["family"] in ("inet", "inet6") and interface["ifname"] != "lo"
    })
    source_filter = " || ".join(f"{protocol}.src == {ip}" for protocol, ip in sources)
    print("送信元（ゲストの観測アドレス）: " + (source_filter or "なし"))
    print("\nフレーム長の合計。再送・制御通信・OS のバックグラウンド通信を含む。")
    print("\n| 区間 | 送信フレーム | 送信バイト | DNS クエリ名 | TLS SNI | 宛先 IP |")
    print("| --- | ---: | ---: | --- | --- | --- |")
    probe_missing = False
    for line in (directory / "windows.tsv").read_text().splitlines():
        name, start, end = line.split()
        window = f"frame.time_epoch >= {start} && frame.time_epoch < {end}"
        fields = ("frame.len", "ip.dst", "ipv6.dst", "dns.qry.name",
                  "tls.handshake.extensions_server_name")
        rows = subprocess.check_output(
            ["tshark", "-n", "-r", str(directory / "emulator.pcap"),
             "-Y", f"({window}) && ({source_filter or 'frame.number == 0'})",
             "-T", "fields", "-E", "occurrence=a",
             *[arg for field in fields for arg in ("-e", field)]],
            text=True,
        )
        (directory / f"{name}-outbound.tsv").write_text(
            "\t".join(fields) + "\n" + rows, encoding="utf-8"
        )
        hosts = defaultdict(set)
        frames = size = 0
        for length, ipv4, ipv6, dns, sni in csv.reader(rows.splitlines(), delimiter="\t"):
            frames += 1
            size += int(length)
            for label, data in (("dns", dns), ("sni", sni), ("ip", ipv4 or ipv6)):
                hosts[label].update(data.split(",") if data else [])
        if name == "capture-probe" and "10.0.2.2" not in hosts["ip"]:
            probe_missing = True
        cells = ["<br>".join(sorted(hosts[label])) or "—" for label in ("dns", "sni", "ip")]
        print(f"| {name} | {frames} | {size} | " + " | ".join(cells) + " |")
    if probe_missing:
        print("\nキャプチャ確認失敗: エミュレータのゲートウェイ宛ての検査パケットが観測されませんでした。")
    return int(probe_missing)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("report", choices=("cer", "traffic"))
    parser.add_argument("path", type=Path)
    args = parser.parse_args()
    raise SystemExit(accuracy(args.path) if args.report == "cer" else traffic(args.path))
