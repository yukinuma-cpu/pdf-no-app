"""Produce CER, emulator traffic, coverage check, and baseline diff reports for the OCR PoC."""
from __future__ import annotations

import argparse
import base64
from collections import defaultdict
import csv
from dataclasses import dataclass, field
import gzip
import ipaddress
import json
from pathlib import Path
import re
import shutil
import socket
import struct
import subprocess
import sys
import unicodedata


GOOGLE_DOMAIN_SUFFIXES = (
    "google.com",
    "googleapis.com",
    "gstatic.com",
    "1e100.net",
    "gvt1.com",
    "gvt2.com",
    "gvt3.com",
    "googleusercontent.com",
    "googleadservices.com",
    "googlesyndication.com",
    "googletagmanager.com",
    "google-analytics.com",
    "firebaseio.com",
    "firebaseapp.com",
    "crashlytics.com",
    "android.com",
    "ggpht.com",
    "pki.goog",
    "google.co.jp",
)

GOOGLE_NETWORKS = tuple(
    ipaddress.ip_network(cidr)
    for cidr in (
        "142.250.0.0/15",
        "172.217.0.0/16",
        "216.58.192.0/19",
        "74.125.0.0/16",
        "64.233.160.0/19",
        "108.177.0.0/17",
        "209.85.128.0/17",
        "216.239.32.0/19",
        "8.8.8.8/32",
        "8.8.4.4/32",
        "2607:f8b0::/32",
        "2001:4860::/32",
    )
)

LOCAL_NETWORKS = tuple(
    ipaddress.ip_network(cidr)
    for cidr in (
        "10.0.2.0/24",
        "127.0.0.0/8",
        "169.254.0.0/16",
        "224.0.0.0/4",
        "255.255.255.255/32",
        "0.0.0.0/32",
        "::/128",
        "::1/128",
        "fe80::/10",
        "fec0::/64",
        "ff00::/8",
    )
)

TSHARK_FIELDS = (
    "frame.number",
    "frame.time_epoch",
    "frame.len",
    "ip.src",
    "ip.dst",
    "ipv6.src",
    "ipv6.dst",
    "ip.proto",
    "ipv6.nxt",
    "tcp.srcport",
    "tcp.dstport",
    "udp.srcport",
    "udp.dstport",
    "tcp.len",
    "udp.length",
    "dns.qry.name",
    "tls.handshake.extensions_server_name",
    "tls.record.content_type",
    "tls.record.length",
)

TSHARK_FALLBACK_FIELDS = (
    "frame.number",
    "frame.time_epoch",
    "frame.len",
    "ip.src",
    "ip.dst",
    "ipv6.src",
    "ipv6.dst",
    "dns.qry.name",
    "tls.handshake.extensions_server_name",
)

REPORT_SCHEMA_VERSION = 2
COVERAGE_TOLERANCE_SEC = 5.0
PROBE_START_DOMAIN = "probe-start.example.invalid"
PROBE_END_DOMAIN = "probe-end.example.invalid"
PROBE_DOMAINS = {PROBE_START_DOMAIN, PROBE_END_DOMAIN}
PROBE_EXTERNAL_IPS = {"8.8.8.8"}
PROBE_LEGACY_IPS = {"10.0.2.2"}
PROBE_WINDOWS = {"capture-probe", "capture-probe-start", "capture-probe-end"}
FLUSH_WINDOWS = {
    "post-ocr-pre-flush",
    "jobscheduler-flush",
    "post-flush-wait",
}
POST_OCR_WINDOWS = {
    "post-ocr-pre-flush",
    "jobscheduler-flush",
    "post-flush-wait",
    "post-force-stop",
    "post-test",
}


def normalize(text: str) -> str:
    return "".join(unicodedata.normalize("NFKC", text).split())


def cer(expected: str, actual: str) -> float:
    previous = list(range(len(actual) + 1))
    for row, reference_char in enumerate(expected, 1):
        current = [row]
        for column, recognized_char in enumerate(actual, 1):
            current.append(
                min(
                    current[-1] + 1,
                    previous[column] + 1,
                    previous[column - 1] + (reference_char != recognized_char),
                )
            )
        previous = current
    return previous[-1] / len(expected)


def parse_sample_logs(log_path: Path) -> tuple[list[dict], list[dict]]:
    """Extract OCR_POC_SAMPLE and OCR_POC_BASELINE_SAMPLE records (single-line or chunked)."""
    if not log_path.exists():
        return [], []
    text = log_path.read_text(encoding="utf-8", errors="replace")
    ocr_samples: list[dict] = []
    baseline_samples: list[dict] = []
    for tag, target in (
        ("OCR_POC_SAMPLE", ocr_samples),
        ("OCR_POC_BASELINE_SAMPLE", baseline_samples),
    ):
        seen_ids: set[str] = set()
        for token in re.findall(rf"{tag} ([A-Za-z0-9+/=]+)", text):
            try:
                record = json.loads(base64.b64decode(token).decode("utf-8"))
            except (ValueError, UnicodeDecodeError):
                continue
            sample_id = str(record.get("id", ""))
            if sample_id and sample_id in seen_ids:
                continue
            if sample_id:
                seen_ids.add(sample_id)
            target.append(record)

        chunk_groups: dict[str, tuple[int, dict[int, str]]] = {}
        chunk_order: list[str] = []
        for sid, idx_s, total_s, payload in re.findall(
            rf"{tag}_CHUNK (\S+) (\d+) (\d+) ([A-Za-z0-9+/=]+)", text
        ):
            idx, total = int(idx_s), int(total_s)
            if total <= 0 or idx < 0 or idx >= total:
                continue
            if sid not in chunk_groups:
                chunk_groups[sid] = (total, {})
                chunk_order.append(sid)
            expected_total, parts = chunk_groups[sid]
            if total == expected_total and idx not in parts:
                parts[idx] = payload
        for sid in chunk_order:
            total, parts = chunk_groups[sid]
            if len(parts) != total:
                continue
            joined = "".join(parts[i] for i in range(total))
            try:
                record = json.loads(base64.b64decode(joined).decode("utf-8"))
            except (ValueError, UnicodeDecodeError):
                continue
            sample_id = str(record.get("id", sid))
            if sample_id and sample_id in seen_ids:
                continue
            if sample_id:
                seen_ids.add(sample_id)
            target.append(record)
    return ocr_samples, baseline_samples


def accuracy(log: Path) -> int:
    scores: dict[str, float] = {}
    samples, _ = parse_sample_logs(log)
    is_long = any(
        sample.get("scenario") == "long" or str(sample.get("id", "")).startswith("long_")
        for sample in samples
    )
    expected_ids = {"long_1", "long_2", "long_3"} if is_long else {"regular", "bold", "small"}
    has_sizes = any("imageBytes" in sample for sample in samples)
    if has_sizes:
        print("| 合成画像 | 文字数 (正解/認識) | PNG サイズ (B) | Raw CER | NFKC・空白除去 CER |")
        print("| --- | ---: | ---: | ---: | ---: |")
    else:
        print("| 合成画像 | 文字数 (正解/認識) | Raw CER | NFKC・空白除去 CER |")
        print("| --- | ---: | ---: | ---: |")
    total_exp_chars = 0
    total_act_chars = 0
    all_actual_parts: list[str] = []
    for sample in samples:
        expected, actual = sample["expected"], sample["actual"]
        raw = cer(expected, actual)
        normalized = cer(normalize(expected), normalize(actual))
        scores[sample["id"]] = normalized
        exp_chars = len(expected)
        act_chars = len(actual)
        total_exp_chars += exp_chars
        total_act_chars += act_chars
        all_actual_parts.append(actual)
        if has_sizes:
            size_text = str(sample.get("imageBytes", "—"))
            print(
                f"| {sample['id']} | {exp_chars} / {act_chars} | {size_text} | {raw:.1%} | {normalized:.1%} |"
            )
        else:
            print(f"| {sample['id']} | {exp_chars} / {act_chars} | {raw:.1%} | {normalized:.1%} |")
    if samples:
        joined_actual = "\n".join(all_actual_parts).encode("utf-8")
        gz_len = len(gzip.compress(joined_actual))
        print(
            f"\n合計文字数: 正解 {total_exp_chars} / 認識 {total_act_chars} 文字"
            f"（認識テキスト UTF-8: {len(joined_actual)} B / gzip: {gz_len} B）"
        )
    missing = expected_ids - scores.keys()
    if missing:
        print("\n未計測: " + ", ".join(sorted(missing)))
    print("\n暫定合格基準: 各画像の正規化 CER が 25% 以下。")
    return int(bool(missing) or any(score > 0.25 for score in scores.values()))


def canonical_ip(addr: str) -> str:
    if not addr:
        return ""
    try:
        return str(ipaddress.ip_address(addr))
    except ValueError:
        return addr


def is_local_ip(addr: str) -> bool:
    if not addr:
        return True
    try:
        ip_obj = ipaddress.ip_address(addr)
    except ValueError:
        return True
    return any(ip_obj in net for net in LOCAL_NETWORKS)


def is_google_domain(domain: str) -> bool:
    host = domain.strip().rstrip(".").lower()
    if not host:
        return False
    return any(host == suffix or host.endswith("." + suffix) for suffix in GOOGLE_DOMAIN_SUFFIXES)


def is_google_ip(addr: str, ip_to_domains: dict[str, set[str]], ip_to_snis: dict[str, set[str]]) -> bool:
    if not addr or is_local_ip(addr):
        return False
    if any(is_google_domain(d) for d in ip_to_domains.get(addr, ())):
        return True
    if any(is_google_domain(s) for s in ip_to_snis.get(addr, ())):
        return True
    try:
        ip_obj = ipaddress.ip_address(addr)
    except ValueError:
        return False
    return any(ip_obj in net for net in GOOGLE_NETWORKS)


def parse_dns_name(buf: bytes, offset: int) -> tuple[str, int]:
    labels: list[str] = []
    jumped = False
    orig_offset = offset
    seen: set[int] = set()
    length_buf = len(buf)
    while offset < length_buf:
        if offset in seen:
            break
        seen.add(offset)
        label_len = buf[offset]
        if label_len == 0:
            offset += 1
            break
        if (label_len & 0xC0) == 0xC0:
            if offset + 1 >= length_buf:
                break
            ptr = ((label_len & 0x3F) << 8) | buf[offset + 1]
            if not jumped:
                orig_offset = offset + 2
                jumped = True
            offset = ptr
        else:
            offset += 1
            if offset + label_len > length_buf:
                break
            labels.append(buf[offset : offset + label_len].decode("utf-8", "replace"))
            offset += label_len
    return ".".join(labels), (orig_offset if jumped else offset)


def parse_dns_message(payload: bytes) -> tuple[list[str], list[tuple[str, str]]]:
    """Return (query_names, [(domain, ip), ...]) from a DNS/mDNS UDP payload."""
    if len(payload) < 12:
        return [], []
    flags, qdcount, ancount = struct.unpack("!HHH", payload[2:8])
    is_response = bool(flags & 0x8000)
    offset = 12
    qnames: list[str] = []
    for _ in range(min(qdcount, 64)):
        if offset >= len(payload):
            break
        name, offset = parse_dns_name(payload, offset)
        offset += 4  # QTYPE + QCLASS
        if name:
            qnames.append(name)
    answers: list[tuple[str, str]] = []
    if is_response:
        for _ in range(min(ancount, 128)):
            if offset >= len(payload):
                break
            name, offset = parse_dns_name(payload, offset)
            if offset + 10 > len(payload):
                break
            rtype, _rclass, _ttl, rdlen = struct.unpack("!HHIH", payload[offset : offset + 10])
            offset += 10
            if offset + rdlen > len(payload):
                break
            rdata = payload[offset : offset + rdlen]
            offset += rdlen
            domain = qnames[0] if qnames else name
            if rtype == 1 and rdlen == 4:
                answers.append((domain, canonical_ip(socket.inet_ntoa(rdata))))
            elif rtype == 28 and rdlen == 16:
                answers.append((domain, canonical_ip(socket.inet_ntop(socket.AF_INET6, rdata))))
    return ([] if is_response else qnames), answers


def extract_client_hello_snis(handshake: bytes) -> list[str]:
    snis: list[str] = []
    if len(handshake) < 38 or handshake[0] != 1:
        return snis
    pos = 38  # handshake header (4) + legacy_version (2) + random (32)
    if pos >= len(handshake):
        return snis
    sid_len = handshake[pos]
    pos += 1 + sid_len
    if pos + 2 > len(handshake):
        return snis
    cs_len = struct.unpack("!H", handshake[pos : pos + 2])[0]
    pos += 2 + cs_len
    if pos >= len(handshake):
        return snis
    cm_len = handshake[pos]
    pos += 1 + cm_len
    if pos + 2 > len(handshake):
        return snis
    ext_len = struct.unpack("!H", handshake[pos : pos + 2])[0]
    pos += 2
    ext_end = min(len(handshake), pos + ext_len)
    while pos + 4 <= ext_end:
        etype, elen = struct.unpack("!HH", handshake[pos : pos + 4])
        pos += 4
        if pos + elen > ext_end:
            break
        if etype == 0 and elen >= 2:  # server_name extension
            list_len = struct.unpack("!H", handshake[pos : pos + 2])[0]
            q = pos + 2
            list_end = min(pos + elen, q + list_len)
            while q + 3 <= list_end:
                ntype = handshake[q]
                nlen = struct.unpack("!H", handshake[q + 1 : q + 3])[0]
                q += 3
                if ntype == 0 and q + nlen <= list_end:
                    snis.append(handshake[q : q + nlen].decode("ascii", "replace"))
                q += nlen
        pos += elen
    return snis


@dataclass
class TlsFlowState:
    next_seq: int | None = None
    not_tls: bool = False
    header_buf: bytearray = field(default_factory=bytearray)
    record_type: int = 0
    record_remaining: int = 0
    handshake_buf: bytearray = field(default_factory=bytearray)
    client_hello_done: bool = False
    sni: str = ""

    def feed(self, seq: int, payload: bytes) -> tuple[list[str], int]:
        if not payload or self.not_tls:
            return [], 0
        # Deduplicate full/partial TCP retransmissions on the directional flow.
        if self.next_seq is not None:
            diff = (seq - self.next_seq) & 0xFFFFFFFF
            if diff > 0x80000000:
                overlap = (self.next_seq - seq) & 0xFFFFFFFF
                if overlap >= len(payload):
                    return [], 0
                payload = payload[overlap:]
                seq = self.next_seq
        self.next_seq = (seq + len(payload)) & 0xFFFFFFFF

        snis: list[str] = []
        app_bytes = 0
        idx = 0
        n = len(payload)
        while idx < n:
            if self.record_remaining > 0:
                take = min(self.record_remaining, n - idx)
                chunk = payload[idx : idx + take]
                if self.record_type == 23:
                    app_bytes += take
                elif self.record_type == 22 and not self.client_hello_done:
                    self.handshake_buf.extend(chunk)
                    if len(self.handshake_buf) >= 4:
                        hs_len = int.from_bytes(self.handshake_buf[1:4], "big")
                        if len(self.handshake_buf) >= 4 + hs_len:
                            found = extract_client_hello_snis(bytes(self.handshake_buf[: 4 + hs_len]))
                            snis.extend(found)
                            if found and not self.sni:
                                self.sni = found[0]
                            self.client_hello_done = True
                            self.handshake_buf.clear()
                self.record_remaining -= take
                idx += take
                continue

            need = 5 - len(self.header_buf)
            take = min(need, n - idx)
            self.header_buf.extend(payload[idx : idx + take])
            idx += take
            if len(self.header_buf) < 5:
                break
            ctype = self.header_buf[0]
            version = struct.unpack("!H", self.header_buf[1:3])[0]
            rlen = struct.unpack("!H", self.header_buf[3:5])[0]
            self.header_buf.clear()
            if ctype not in (20, 21, 22, 23) or version not in (
                0x0300,
                0x0301,
                0x0302,
                0x0303,
                0x0304,
            ) or rlen > 18432:
                self.not_tls = True
                break
            self.record_type = ctype
            self.record_remaining = rlen
        return snis, app_bytes


def extract_http_host(payload: bytes) -> str:
    if not payload:
        return ""
    prefixes = (b"GET ", b"POST ", b"PUT ", b"HEAD ", b"DELETE ", b"PATCH ", b"OPTIONS ", b"CONNECT ")
    if not payload.startswith(prefixes):
        return ""
    header_end = payload.find(b"\r\n\r\n")
    head = payload[: header_end if header_end != -1 else 2048].decode("latin-1", "replace")
    for line in head.split("\r\n")[1:]:
        if line.lower().startswith("host:"):
            return line.split(":", 1)[1].strip().split(":", 1)[0]
    return ""


@dataclass
class PacketInfo:
    frame_no: int
    ts: float
    frame_len: int
    src_ip: str = ""
    dst_ip: str = ""
    proto: str = ""
    src_port: int | None = None
    dst_port: int | None = None
    tcp_payload_len: int = 0
    udp_payload_len: int = 0
    tls_app_data_bytes: int = 0
    dns_queries: list[str] = field(default_factory=list)
    tls_snis: list[str] = field(default_factory=list)
    tls_flow_sni: str = ""
    http_host: str = ""


def parse_l3_offset(pkt: bytes, linktype: int) -> tuple[int | None, int | None]:
    """Return (ethertype, l3_offset) for supported pcap linktypes."""
    if linktype == 1:  # Ethernet
        if len(pkt) < 14:
            return None, None
        eth_type = struct.unpack("!H", pkt[12:14])[0]
        offset = 14
        while eth_type in (0x8100, 0x88A8) and offset + 4 <= len(pkt):
            eth_type = struct.unpack("!H", pkt[offset + 2 : offset + 4])[0]
            offset += 4
        return eth_type, offset
    if linktype == 113:  # Linux SLL
        if len(pkt) < 16:
            return None, None
        return struct.unpack("!H", pkt[14:16])[0], 16
    if linktype == 276:  # Linux SLL2
        if len(pkt) < 20:
            return None, None
        return struct.unpack("!H", pkt[0:2])[0], 20
    if linktype == 101:  # Raw IP
        if not pkt:
            return None, None
        ver = pkt[0] >> 4
        return (0x0800 if ver == 4 else 0x86DD if ver == 6 else None), 0
    return None, None


def proto_name(num: int) -> str:
    return {
        1: "ICMP",
        2: "IGMP",
        6: "TCP",
        17: "UDP",
        58: "ICMPv6",
    }.get(num, str(num))


def parse_pcap(pcap_path: Path) -> tuple[list[PacketInfo], dict]:
    data = pcap_path.read_bytes()
    meta: dict = {
        "file_size": len(data),
        "packet_count": 0,
        "min_ts": None,
        "max_ts": None,
        "truncated": False,
        "linktype": None,
        "ip_to_domains": defaultdict(set),
        "ip_to_snis": defaultdict(set),
    }
    if len(data) < 24:
        meta["truncated"] = True
        return [], meta

    magic_le = struct.unpack("<I", data[:4])[0]
    if magic_le == 0xA1B2C3D4:
        endian, ts_div = "<", 1_000_000.0
    elif magic_le == 0xD4C3B2A1:
        endian, ts_div = ">", 1_000_000.0
    elif magic_le == 0xA1B23C4D:
        endian, ts_div = "<", 1_000_000_000.0
    elif magic_le == 0x4D3CB2A1:
        endian, ts_div = ">", 1_000_000_000.0
    else:
        raise ValueError(f"Unsupported pcap magic: 0x{magic_le:08x}")

    _magic, _vmaj, _vmin, _tz, _sf, _snaplen, linktype = struct.unpack(endian + "IHHiIII", data[:24])
    meta["linktype"] = linktype

    packets: list[PacketInfo] = []
    tls_flows: dict[tuple[str, int, str, int], TlsFlowState] = {}
    offset = 24
    frame_no = 0
    total = len(data)

    while offset < total:
        if offset + 16 > total:
            meta["truncated"] = True
            break
        ts_sec, ts_sub, incl_len, orig_len = struct.unpack(endian + "IIII", data[offset : offset + 16])
        offset += 16
        if offset + incl_len > total:
            meta["truncated"] = True
            break
        raw = data[offset : offset + incl_len]
        offset += incl_len
        frame_no += 1
        ts = ts_sec + ts_sub / ts_div
        if meta["min_ts"] is None or ts < meta["min_ts"]:
            meta["min_ts"] = ts
        if meta["max_ts"] is None or ts > meta["max_ts"]:
            meta["max_ts"] = ts

        info = PacketInfo(frame_no=frame_no, ts=ts, frame_len=orig_len)
        eth_type, l3_off = parse_l3_offset(raw, linktype)
        l4: bytes = b""
        ip_proto_num: int | None = None

        if eth_type == 0x0800 and l3_off is not None and l3_off + 20 <= len(raw):
            ihl = (raw[l3_off] & 0x0F) * 4
            tot_len = struct.unpack("!H", raw[l3_off + 2 : l3_off + 4])[0]
            ip_proto_num = raw[l3_off + 9]
            info.src_ip = canonical_ip(socket.inet_ntoa(raw[l3_off + 12 : l3_off + 16]))
            info.dst_ip = canonical_ip(socket.inet_ntoa(raw[l3_off + 16 : l3_off + 20]))
            info.proto = proto_name(ip_proto_num)
            ip_end = min(len(raw), l3_off + tot_len) if tot_len >= ihl else len(raw)
            if ihl >= 20 and l3_off + ihl <= ip_end:
                l4 = raw[l3_off + ihl : ip_end]
        elif eth_type == 0x86DD and l3_off is not None and l3_off + 40 <= len(raw):
            payload_len = struct.unpack("!H", raw[l3_off + 4 : l3_off + 6])[0]
            nh = raw[l3_off + 6]
            info.src_ip = canonical_ip(socket.inet_ntop(socket.AF_INET6, raw[l3_off + 8 : l3_off + 24]))
            info.dst_ip = canonical_ip(socket.inet_ntop(socket.AF_INET6, raw[l3_off + 24 : l3_off + 40]))
            pos = l3_off + 40
            ip_end = min(len(raw), pos + payload_len)
            while nh in (0, 43, 44, 60) and pos + 8 <= ip_end:
                next_nh = raw[pos]
                if nh == 44:  # Fragment header is fixed 8 bytes
                    pos += 8
                else:
                    ext_len = (raw[pos + 1] + 1) * 8
                    pos += ext_len
                nh = next_nh
            ip_proto_num = nh
            info.proto = proto_name(nh)
            if pos <= ip_end:
                l4 = raw[pos:ip_end]
        elif eth_type == 0x0806:
            info.proto = "ARP"

        if ip_proto_num == 17 and len(l4) >= 8:  # UDP
            sp, dp, ulen = struct.unpack("!HHH", l4[:6])
            info.src_port, info.dst_port = sp, dp
            udp_payload = l4[8 : min(len(l4), ulen)] if ulen >= 8 else l4[8:]
            info.udp_payload_len = len(udp_payload)
            if dp in (53, 5353) or sp in (53, 5353):
                queries, answers = parse_dns_message(udp_payload)
                if queries:
                    info.dns_queries.extend(queries)
                for domain, ans_ip in answers:
                    if domain and ans_ip:
                        meta["ip_to_domains"][ans_ip].add(domain)
        elif ip_proto_num == 6 and len(l4) >= 20:  # TCP
            sp, dp, seq = struct.unpack("!HHI", l4[:8])
            doff = ((l4[12] >> 4) & 0x0F) * 4
            info.src_port, info.dst_port = sp, dp
            if doff >= 20 and doff <= len(l4):
                tcp_payload = l4[doff:]
                info.tcp_payload_len = len(tcp_payload)
                if tcp_payload:
                    flow_key = (info.src_ip, sp, info.dst_ip, dp)
                    flow = tls_flows.setdefault(flow_key, TlsFlowState())
                    snis, app_bytes = flow.feed(seq, tcp_payload)
                    if snis:
                        info.tls_snis.extend(snis)
                        for sni in snis:
                            meta["ip_to_snis"][info.dst_ip].add(sni)
                    if flow.sni:
                        info.tls_flow_sni = flow.sni
                    info.tls_app_data_bytes = app_bytes
                    if flow.not_tls:
                        host = extract_http_host(tcp_payload)
                        if host:
                            info.http_host = host
                            meta["ip_to_domains"][info.dst_ip].add(host)

        packets.append(info)

    meta["packet_count"] = len(packets)
    return packets, meta


def run_tshark_dump(pcap_path: Path, out_dir: Path, packets: list[PacketInfo], meta: dict) -> dict:
    """Run tshark -T fields once without display filter, save raw TSV, and merge extra DNS/SNI."""
    tshark = shutil.which("tshark")
    result_info = {"available": bool(tshark), "ok": False, "file": None, "error": None}
    if not tshark:
        return result_info

    raw_path = out_dir / "tshark-fields.tsv"
    stderr_path = out_dir / "tshark-stderr.txt"
    for fields in (TSHARK_FIELDS, TSHARK_FALLBACK_FIELDS):
        cmd = [
            tshark,
            "-n",
            "-r",
            str(pcap_path),
            "-T",
            "fields",
            "-E",
            "header=y",
            "-E",
            "occurrence=a",
            *[arg for f in fields for arg in ("-e", f)],
        ]
        proc = subprocess.run(cmd, capture_output=True, text=True, encoding="utf-8", errors="replace")
        if proc.stderr.strip():
            stderr_path.write_text(proc.stderr, encoding="utf-8")
        if proc.returncode == 0:
            raw_path.write_text(proc.stdout, encoding="utf-8")
            result_info["ok"] = True
            result_info["file"] = raw_path.name
            merge_tshark_fields(proc.stdout, packets, meta)
            return result_info
        result_info["error"] = proc.stderr.strip() or f"exit code {proc.returncode}"
    return result_info


def merge_tshark_fields(tsv_text: str, packets: list[PacketInfo], meta: dict) -> None:
    by_frame = {pkt.frame_no: pkt for pkt in packets}
    flow_snis: dict[tuple[str, int, str, int], str] = {}
    reader = csv.DictReader(tsv_text.splitlines(), delimiter="\t")
    for row in reader:
        try:
            frame_no = int(row.get("frame.number", "") or 0)
        except ValueError:
            continue
        pkt = by_frame.get(frame_no)
        if pkt is None:
            continue
        dns_val = (row.get("dns.qry.name") or "").strip()
        if dns_val:
            for name in dns_val.split(","):
                name = name.strip()
                if name and name not in pkt.dns_queries:
                    pkt.dns_queries.append(name)
        sni_val = (row.get("tls.handshake.extensions_server_name") or "").strip()
        if sni_val:
            for sni in sni_val.split(","):
                sni = sni.strip()
                if sni and sni not in pkt.tls_snis:
                    pkt.tls_snis.append(sni)
                    if pkt.dst_ip:
                        meta["ip_to_snis"][pkt.dst_ip].add(sni)
                if sni and pkt.proto == "TCP" and pkt.src_port is not None and pkt.dst_port is not None:
                    flow_key = (pkt.src_ip, pkt.src_port, pkt.dst_ip, pkt.dst_port)
                    flow_snis.setdefault(flow_key, sni)
    if flow_snis:
        for pkt in packets:
            if (
                not pkt.tls_flow_sni
                and pkt.proto == "TCP"
                and pkt.src_port is not None
                and pkt.dst_port is not None
            ):
                sni = flow_snis.get((pkt.src_ip, pkt.src_port, pkt.dst_ip, pkt.dst_port), "")
                if sni:
                    pkt.tls_flow_sni = sni


def write_packets_tsv(path: Path, packets: list[PacketInfo], ip_to_domains: dict[str, set[str]], ip_to_snis: dict[str, set[str]]) -> None:
    header = (
        "frame.number",
        "frame.time_epoch",
        "frame.len",
        "src.ip",
        "dst.ip",
        "proto",
        "dst.port",
        "tcp.len",
        "udp.len",
        "tls.app_data_len",
        "dns.qry.name",
        "tls.sni",
        "http.host",
        "dest_class",
        "src.port",
        "tls.flow_sni",
    )
    lines = ["\t".join(header)]
    for pkt in packets:
        dest_class = classify_dest(pkt.dst_ip, ip_to_domains, ip_to_snis)
        lines.append(
            "\t".join(
                (
                    str(pkt.frame_no),
                    f"{pkt.ts:.6f}",
                    str(pkt.frame_len),
                    pkt.src_ip,
                    pkt.dst_ip,
                    pkt.proto,
                    "" if pkt.dst_port is None else str(pkt.dst_port),
                    str(pkt.tcp_payload_len),
                    str(pkt.udp_payload_len),
                    str(pkt.tls_app_data_bytes),
                    ",".join(pkt.dns_queries),
                    ",".join(pkt.tls_snis),
                    pkt.http_host,
                    dest_class,
                    "" if pkt.src_port is None else str(pkt.src_port),
                    pkt.tls_flow_sni,
                )
            )
        )
    path.write_text("\n".join(lines) + "\n", encoding="utf-8")


def classify_dest(dst_ip: str, ip_to_domains: dict[str, set[str]], ip_to_snis: dict[str, set[str]]) -> str:
    if not dst_ip or is_local_ip(dst_ip):
        return "local"
    if is_google_ip(dst_ip, ip_to_domains, ip_to_snis):
        return "google"
    return "external"


def load_guest_sources(interfaces_path: Path) -> list[str]:
    addresses = json.loads(interfaces_path.read_text(encoding="utf-8"))
    sources = {
        canonical_ip(address["local"])
        for interface in addresses
        for address in interface.get("addr_info", [])
        if address.get("family") in ("inet", "inet6") and interface.get("ifname") != "lo"
    }
    return sorted(ip for ip in sources if ip)


def load_windows(windows_path: Path) -> list[tuple[str, float, float]]:
    windows: list[tuple[str, float, float]] = []
    if not windows_path.exists():
        return windows
    for raw_line in windows_path.read_text(encoding="utf-8").splitlines():
        line = raw_line.strip()
        if not line:
            continue
        name, start_s, end_s = line.split()
        windows.append((name, float(start_s), float(end_s)))
    return windows


def normalize_host(host: str) -> str:
    return host.strip().rstrip(".").lower()


def summarize_packets(
    packets: list[PacketInfo],
    ip_to_domains: dict[str, set[str]],
    ip_to_snis: dict[str, set[str]],
) -> dict:
    dns: set[str] = set()
    sni: set[str] = set()
    flow_snis: set[str] = set()
    tls_app_data_by_host: dict[str, int] = defaultdict(int)
    ips: set[str] = set()
    google_hosts: set[str] = set()
    external_ips: set[str] = set()
    frames = frame_bytes = tcp_bytes = tls_app_bytes = quic_udp_bytes = 0
    google_frames = google_bytes = google_tls_app_bytes = 0
    external_frames = external_bytes = external_tls_app_bytes = 0

    for pkt in packets:
        frames += 1
        frame_bytes += pkt.frame_len
        tcp_bytes += pkt.tcp_payload_len
        tls_app_bytes += pkt.tls_app_data_bytes
        if pkt.proto == "UDP" and pkt.dst_port == 443:
            quic_udp_bytes += pkt.udp_payload_len
        dns.update(pkt.dns_queries)
        sni.update(pkt.tls_snis)
        flow_host = pkt.tls_flow_sni or (pkt.tls_snis[0] if pkt.tls_snis else "")
        if flow_host:
            flow_snis.add(flow_host)
            if pkt.tls_app_data_bytes > 0:
                tls_app_data_by_host[flow_host] += pkt.tls_app_data_bytes
        if pkt.dst_ip:
            ips.add(pkt.dst_ip)
        dest_class = classify_dest(pkt.dst_ip, ip_to_domains, ip_to_snis)
        if dest_class in ("google", "external"):
            external_frames += 1
            external_bytes += pkt.frame_len
            external_tls_app_bytes += pkt.tls_app_data_bytes
            external_ips.add(pkt.dst_ip)
        if dest_class == "google":
            google_frames += 1
            google_bytes += pkt.frame_len
            google_tls_app_bytes += pkt.tls_app_data_bytes
            google_hosts.update(ip_to_snis.get(pkt.dst_ip, ()))
            google_hosts.update(ip_to_domains.get(pkt.dst_ip, ()))

    return {
        "frames": frames,
        "bytes": frame_bytes,
        "tcp_payload_bytes": tcp_bytes,
        "tls_app_data_bytes": tls_app_bytes,
        "quic_udp_bytes": quic_udp_bytes,
        "google_frames": google_frames,
        "google_bytes": google_bytes,
        "google_tls_app_data_bytes": google_tls_app_bytes,
        "google_hosts": sorted(google_hosts),
        "external_frames": external_frames,
        "external_bytes": external_bytes,
        "external_tls_app_data_bytes": external_tls_app_bytes,
        "external_ips": sorted(external_ips),
        "dns": sorted(dns),
        "sni": sorted(sni),
        "flow_snis": sorted(flow_snis),
        "tls_app_data_by_host": dict(sorted(tls_app_data_by_host.items())),
        "ips": sorted(ips),
    }


def find_probe_packets(
    outbound_packets: list[PacketInfo],
    win_start: float,
    win_end: float,
    expected_domain: str,
    tolerance_sec: float = COVERAGE_TOLERANCE_SEC,
) -> dict:
    """Locate a start/end capture probe packet near the probe window."""
    low = win_start - tolerance_sec
    high = win_end + tolerance_sec
    target_domain = normalize_host(expected_domain)
    dns_hits: list[PacketInfo] = []
    ext_hits: list[PacketInfo] = []
    legacy_hits: list[PacketInfo] = []

    for pkt in outbound_packets:
        if not (low <= pkt.ts <= high):
            continue
        if any(normalize_host(q) == target_domain for q in pkt.dns_queries):
            dns_hits.append(pkt)
        elif pkt.dst_ip in PROBE_EXTERNAL_IPS:
            ext_hits.append(pkt)
        elif pkt.dst_ip in PROBE_LEGACY_IPS:
            legacy_hits.append(pkt)

    for kind, hits in (
        ("dns", dns_hits),
        ("external_ip", ext_hits),
        ("legacy_10_0_2_2", legacy_hits),
    ):
        if hits:
            first = hits[0]
            return {
                "found": True,
                "kind": kind,
                "count": len(hits),
                "first_ts": first.ts,
                "offset_from_window_start_sec": round(first.ts - win_start, 3),
                "target": expected_domain if kind == "dns" else first.dst_ip,
            }
    return {
        "found": False,
        "kind": None,
        "count": 0,
        "first_ts": None,
        "offset_from_window_start_sec": None,
        "target": expected_domain,
    }


def uid_totals(path: Path) -> dict[int, list[int]]:
    """Read untagged UID histories, which already include tagged traffic."""
    totals: dict[int, list[int]] = {}
    uid = None
    for line in path.read_text(encoding="utf-8", errors="replace").splitlines():
        if line.strip() == "UID tag stats:":
            break
        identity = re.search(r"\buid=(\d+).*?\btag=(0x[0-9a-f]+|\d+)", line)
        if identity:
            uid = int(identity[1]) if int(identity[2], 0) == 0 else None
            if uid is not None:
                totals.setdefault(uid, [0, 0])
            continue
        traffic = re.search(r"\b(?:rb|rxBytes)=(\d+).*?\b(?:tb|txBytes)=(\d+)", line)
        if traffic and uid is not None:
            totals[uid][0] += int(traffic[1])
            totals[uid][1] += int(traffic[2])
    return totals


def model_install_stats(directory: Path, packets: list[PacketInfo], guests: set[str],
                        start: float, end: float, domains: dict, snis: dict) -> dict:
    peers: dict[str, list[int]] = {}
    for pkt in packets:
        if not start <= pkt.ts < end:
            continue
        if pkt.src_ip in guests and pkt.dst_ip:
            peers.setdefault(pkt.dst_ip, [0, 0])[1] += pkt.frame_len
        elif pkt.dst_ip in guests and pkt.src_ip:
            peers.setdefault(pkt.src_ip, [0, 0])[0] += pkt.frame_len

    uid_file = directory / "package-uids.txt"
    before_file = directory / "netstats-before.txt"
    after_file = directory / "netstats-after.txt"
    packages = uid_file.read_text(encoding="utf-8") if uid_file.exists() else ""
    before = uid_totals(before_file) if before_file.exists() else {}
    after = uid_totals(after_file) if after_file.exists() else {}
    uid_rows = []
    for package in ("jp.pdfnoapp.app", "com.google.android.gms"):
        match = re.search(rf"^package:{re.escape(package)}\s+uid:(\d+)", packages, re.M)
        uid = int(match[1]) if match else None
        delta = None
        if uid is not None and (before or after):
            values = [end - start for start, end in zip(before.get(uid, [0, 0]), after.get(uid, [0, 0]))]
            if min(values) >= 0:
                delta = values
        uid_rows.append({"package": package, "uid": uid, "delta": delta})

    install_log = (directory / "model-install.log").read_text(encoding="utf-8", errors="replace")
    total_sizes = [int(size) for size in re.findall(r"OCR_POC_MODEL_PROGRESS \d+/(\d+)", install_log)]
    return {
        "sdk_total_download_bytes": max(total_sizes, default=None),
        "peers": [
            {"ip": ip, "hosts": sorted(snis.get(ip, set()) | domains.get(ip, set())), "bytes": counts}
            for ip, counts in sorted(peers.items(), key=lambda row: sum(row[1]), reverse=True)
        ],
        "uids": uid_rows,
    }


def analyze_directory(
    directory: Path,
    mode: str | None = None,
    variant: str | None = None,
    strict_coverage: bool = True,
) -> dict:
    sources = load_guest_sources(directory / "interfaces.json")
    source_set = set(sources)
    windows = load_windows(directory / "windows.tsv")
    pcap_path = directory / "emulator.pcap"

    if mode is None:
        window_names = {w[0] for w in windows}
        mode = "online" if (window_names & PROBE_WINDOWS) else "offline"

    packets, meta = parse_pcap(pcap_path)
    tshark_info = run_tshark_dump(pcap_path, directory, packets, meta)
    ip_to_domains: dict[str, set[str]] = meta["ip_to_domains"]
    ip_to_snis: dict[str, set[str]] = meta["ip_to_snis"]

    write_packets_tsv(directory / "packets-raw.tsv", packets, ip_to_domains, ip_to_snis)

    outbound_packets = [pkt for pkt in packets if pkt.src_ip in source_set]
    window_results: list[dict] = []

    if windows:
        first_start = min(w[1] for w in windows)
        last_end = max(w[2] for w in windows)
        pre_pkts = [pkt for pkt in outbound_packets if pkt.ts < first_start]
        if pre_pkts:
            summary = summarize_packets(pre_pkts, ip_to_domains, ip_to_snis)
            write_packets_tsv(directory / "pre-window-outbound.tsv", pre_pkts, ip_to_domains, ip_to_snis)
            window_results.append(
                {
                    "name": "pre-window (区間開始前)",
                    "key": "pre-window",
                    "start": meta["min_ts"],
                    "end": first_start,
                    "duration_sec": max(0.0, first_start - (meta["min_ts"] or first_start)),
                    "is_outside": True,
                    **summary,
                }
            )

        for name, start, end in windows:
            win_pkts = [pkt for pkt in outbound_packets if start <= pkt.ts < end]
            write_packets_tsv(directory / f"{name}-outbound.tsv", win_pkts, ip_to_domains, ip_to_snis)
            summary = summarize_packets(win_pkts, ip_to_domains, ip_to_snis)
            window_results.append(
                {
                    "name": name,
                    "key": name,
                    "start": start,
                    "end": end,
                    "duration_sec": max(0.0, end - start),
                    "is_outside": False,
                    **summary,
                }
            )

        post_pkts = [pkt for pkt in outbound_packets if pkt.ts >= last_end]
        if post_pkts:
            summary = summarize_packets(post_pkts, ip_to_domains, ip_to_snis)
            write_packets_tsv(directory / "post-window-outbound.tsv", post_pkts, ip_to_domains, ip_to_snis)
            window_results.append(
                {
                    "name": "post-window (区間終了後)",
                    "key": "post-window",
                    "start": last_end,
                    "end": meta["max_ts"],
                    "duration_sec": max(0.0, (meta["max_ts"] or last_end) - last_end),
                    "is_outside": True,
                    **summary,
                }
            )

    errors: list[str] = []
    notes: list[str] = []
    probes: dict[str, dict] = {}
    if meta["truncated"] or meta["file_size"] < 24:
        errors.append("emulator.pcap が途中で切れているか壊れています（ファイル破損または未フラッシュ）。")
    if not windows:
        errors.append("windows.tsv に計測区間が記録されていません。")

    by_key = {row["key"]: row for row in window_results}
    measurement_windows = [w for w in windows if w[0] not in PROBE_WINDOWS]

    if mode == "online" and strict_coverage:
        if meta["packet_count"] == 0 or meta["min_ts"] is None or meta["max_ts"] is None:
            errors.append("オンライン検証ですが emulator.pcap にパケットが 1 件も記録されていません。")
        else:
            start_probe_key = (
                "capture-probe-start"
                if "capture-probe-start" in by_key
                else "capture-probe"
                if "capture-probe" in by_key
                else None
            )
            if start_probe_key is None:
                errors.append("開始プローブ区間（capture-probe-start）が windows.tsv にありません。")
            else:
                row = by_key[start_probe_key]
                probe = find_probe_packets(
                    outbound_packets, row["start"], row["end"], PROBE_START_DOMAIN
                )
                probes["start"] = probe
                if not probe["found"]:
                    errors.append(
                        f"開始プローブ失敗: {start_probe_key} 区間（±{COVERAGE_TOLERANCE_SEC:.0f}秒）で "
                        f"{PROBE_START_DOMAIN} DNS クエリまたは外部プローブ（8.8.8.8）が観測されませんでした"
                        "（wlan0 経由で -tcpdump の対象外になった可能性）。"
                    )

            if "capture-probe-end" in by_key:
                row = by_key["capture-probe-end"]
                probe = find_probe_packets(
                    outbound_packets, row["start"], row["end"], PROBE_END_DOMAIN
                )
                probes["end"] = probe
                if not probe["found"]:
                    errors.append(
                        f"終了プローブ失敗: capture-probe-end 区間（±{COVERAGE_TOLERANCE_SEC:.0f}秒）で "
                        f"{PROBE_END_DOMAIN} DNS クエリまたは外部プローブ（8.8.8.8）が観測されませんでした"
                        "（pcap 書き出し途中で切断・未フラッシュの可能性）。"
                    )
            else:
                errors.append("終了プローブ区間（capture-probe-end）が windows.tsv にありません。")

            if measurement_windows:
                m_start = min(w[1] for w in measurement_windows)
                m_end = max(w[2] for w in measurement_windows)
                if meta["min_ts"] > m_start + COVERAGE_TOLERANCE_SEC:
                    errors.append(
                        f"pcap 開始時刻 ({meta['min_ts']:.3f}) が最初の計測区間開始 ({m_start:.3f}) より"
                        f" {meta['min_ts'] - m_start:.1f} 秒後です（許容: {COVERAGE_TOLERANCE_SEC:.0f} 秒）。"
                    )
                if meta["max_ts"] + COVERAGE_TOLERANCE_SEC < m_end:
                    errors.append(
                        f"pcap 最終パケット時刻 ({meta['max_ts']:.3f}) が最終計測区間終了 ({m_end:.3f}) より"
                        f" {m_end - meta['max_ts']:.1f} 秒前です（許容: {COVERAGE_TOLERANCE_SEC:.0f} 秒）。"
                    )
                elif meta["max_ts"] < m_end:
                    notes.append(
                        f"pcap 最終パケット時刻 ({meta['max_ts']:.3f}) は最終計測区間終了 ({m_end:.3f}) より "
                        f"{m_end - meta['max_ts']:.1f} 秒前ですが、許容範囲（{COVERAGE_TOLERANCE_SEC:.0f} 秒）内です。"
                    )
    elif mode == "offline" and strict_coverage:
        # Offline mode requires no probe; check only pcap integrity / time range.
        # Observed traffic never fails the job (recorded as an observation note).
        if meta["packet_count"] > 0 and measurement_windows and meta["min_ts"] is not None:
            m_end = max(w[2] for w in measurement_windows)
            if meta["min_ts"] > m_end + COVERAGE_TOLERANCE_SEC:
                errors.append(
                    f"pcap 開始時刻 ({meta['min_ts']:.3f}) が全計測区間終了 ({m_end:.3f}) より後です。"
                )
        leaked = [
            f"{row['key']} ({row['external_frames']} frames / {row['external_bytes']} B)"
            for row in window_results
            if not row["is_outside"] and row["external_frames"] > 0
        ]
        if leaked:
            notes.append("オフライン検証中に外部宛て送信を観測（ジョブ失敗にはせず記録）: " + ", ".join(leaked))

    ocr_samples, baseline_samples = parse_sample_logs(directory / "test.log")
    samples = ocr_samples or baseline_samples
    inferred_variant = variant
    if inferred_variant is None:
        if baseline_samples and not ocr_samples:
            inferred_variant = "baseline"
        elif any(
            s.get("scenario") == "long" or str(s.get("id", "")).startswith("long_")
            for s in samples
        ):
            inferred_variant = "mlkit-long"
        else:
            inferred_variant = "mlkit"

    install = next(((start, end) for name, start, end in windows if name == "model-install"), None)
    model_install = (
        model_install_stats(directory, packets, source_set, *install, ip_to_domains, ip_to_snis)
        if install else None
    )
    if model_install and any(row["delta"] is None for row in model_install["uids"]):
        errors.append("モデル取得区間のアプリ/GMS UID 差分を確認できません。netstats の生データを参照してください。")
    report_data = {
        "schema_version": REPORT_SCHEMA_VERSION,
        "variant": inferred_variant,
        "mode": mode,
        "guest_sources": sources,
        "pcap": {
            "file_size": meta["file_size"],
            "packet_count": meta["packet_count"],
            "min_ts": meta["min_ts"],
            "max_ts": meta["max_ts"],
            "truncated": meta["truncated"],
            "linktype": meta["linktype"],
        },
        "tshark": tshark_info,
        "probes": probes,
        "windows": window_results,
        "model_install": model_install,
        "samples": samples,
        "ip_to_domains": {k: sorted(v) for k, v in sorted(ip_to_domains.items())},
        "ip_to_snis": {k: sorted(v) for k, v in sorted(ip_to_snis.items())},
        "notes": notes,
        "errors": errors,
    }
    (directory / "traffic.json").write_text(
        json.dumps(report_data, ensure_ascii=False, indent=2) + "\n", encoding="utf-8"
    )
    return report_data


def format_list(items: list[str]) -> str:
    return "<br>".join(items) if items else "—"


def sum_windows(window_rows: list[dict], keys: set[str]) -> dict:
    selected = [row for row in window_rows if row["key"] in keys]
    tls_by_host: dict[str, int] = defaultdict(int)
    for row in selected:
        for host, byte_count in row.get("tls_app_data_by_host", {}).items():
            tls_by_host[host] += int(byte_count)
    return {
        "frames": sum(r["frames"] for r in selected),
        "bytes": sum(r["bytes"] for r in selected),
        "tls_app_data_bytes": sum(r["tls_app_data_bytes"] for r in selected),
        "quic_udp_bytes": sum(r["quic_udp_bytes"] for r in selected),
        "google_frames": sum(r["google_frames"] for r in selected),
        "google_bytes": sum(r["google_bytes"] for r in selected),
        "google_tls_app_data_bytes": sum(r["google_tls_app_data_bytes"] for r in selected),
        "external_frames": sum(r["external_frames"] for r in selected),
        "external_bytes": sum(r["external_bytes"] for r in selected),
        "external_tls_app_data_bytes": sum(r["external_tls_app_data_bytes"] for r in selected),
        "dns": sorted({d for r in selected for d in r["dns"]}),
        "sni": sorted({s for r in selected for s in r["sni"]}),
        "flow_snis": sorted({s for r in selected for s in r.get("flow_snis", [])}),
        "tls_app_data_by_host": dict(sorted(tls_by_host.items())),
        "ips": sorted({i for r in selected for i in r["ips"]}),
    }


def collect_all_hosts(report_data: dict) -> set[str]:
    hosts: set[str] = set()
    for row in report_data.get("windows", []):
        for h in row.get("dns", []):
            hosts.add(normalize_host(h))
        for h in row.get("sni", []):
            hosts.add(normalize_host(h))
        for h in row.get("flow_snis", []):
            hosts.add(normalize_host(h))
        for h in row.get("tls_app_data_by_host", {}):
            hosts.add(normalize_host(h))
    hosts.discard("")
    return hosts


def window_unique_hosts_summary(row: dict, excluded_hosts: set[str]) -> tuple[list[str], dict[str, int], set[str]]:
    """Return (sorted_unique_hosts, {host: tls_app_bytes}, reused_only_hosts) for a window row."""
    dns_norm = {normalize_host(h) for h in row.get("dns", []) if normalize_host(h)}
    sni_norm = {normalize_host(h) for h in row.get("sni", []) if normalize_host(h)}
    flow_norm = {normalize_host(h) for h in row.get("flow_snis", []) if normalize_host(h)}
    tls_map: dict[str, int] = defaultdict(int)
    for host, byte_count in row.get("tls_app_data_by_host", {}).items():
        nh = normalize_host(host)
        if nh:
            tls_map[nh] += int(byte_count)

    all_win_hosts = dns_norm | sni_norm | flow_norm | set(tls_map.keys())
    unique_hosts = sorted(all_win_hosts - excluded_hosts - PROBE_DOMAINS)
    reused_only = {h for h in unique_hosts if h not in dns_norm and h not in sni_norm}
    unique_tls = {h: tls_map.get(h, 0) for h in unique_hosts}
    return unique_hosts, unique_tls, reused_only


def print_unique_host_table(
    title: str,
    run_data: dict,
    baseline_all_hosts: set[str],
) -> dict:
    """Print per-window table of hosts present in run_data but absent in baseline."""
    print(f"\n### {title}\n")
    print(
        "Baseline 全区間（pre-window を含む）に現れない DNS / TLS SNI（再利用中 TLS フローの SNI を含む）を抽出し、"
        "そのホスト宛の TLS AppData バイト数を集計した表。\n"
    )
    print(
        "| 区間 | ML Kit 固有ホスト（Baseline 不在） | ホスト別 TLS AppData (B) | 固有ホスト TLS AppData 合計 (B) |"
    )
    print("| --- | --- | --- | ---: |")

    flush_host_totals: dict[str, int] = defaultdict(int)
    ocr_post_host_totals: dict[str, int] = defaultdict(int)
    ocr_post_keys = {"ocr-test"} | POST_OCR_WINDOWS

    for row in run_data.get("windows", []):
        if row.get("is_outside") or row["key"] in PROBE_WINDOWS:
            continue
        unique_hosts, unique_tls, reused_only = window_unique_hosts_summary(row, baseline_all_hosts)
        host_cells: list[str] = []
        tls_cells: list[str] = []
        for h in unique_hosts:
            tag = "（既存 TLS 接続再利用）" if h in reused_only else ""
            host_cells.append(f"{h}{tag}")
            tls_cells.append(f"{h}: {unique_tls[h]} B")
            if row["key"] in FLUSH_WINDOWS:
                flush_host_totals[h] += unique_tls[h]
            if row["key"] in ocr_post_keys:
                ocr_post_host_totals[h] += unique_tls[h]
        total_tls = sum(unique_tls.values())
        print(
            f"| {row['key']} | {format_list(host_cells)} | {format_list(tls_cells)} | {total_tls} |"
        )

    for label, totals in (
        ("**OCR 後フラッシュ区間合計（post-ocr-pre-flush / jobscheduler-flush / post-flush-wait）**", flush_host_totals),
        ("**ocr-test + OCR 後合計**", ocr_post_host_totals),
    ):
        hosts_sorted = sorted(totals.keys())
        tls_cells = [f"{h}: {totals[h]} B" for h in hosts_sorted]
        print(
            f"| {label} | {format_list(hosts_sorted)} | {format_list(tls_cells)} | **{sum(totals.values())}** |"
        )

    return {
        "flush_by_host": dict(sorted(flush_host_totals.items())),
        "flush_total": sum(flush_host_totals.values()),
        "ocr_post_by_host": dict(sorted(ocr_post_host_totals.items())),
        "ocr_post_total": sum(ocr_post_host_totals.values()),
    }


def summarize_samples_text(samples: list[dict]) -> dict:
    expected_texts = [str(s.get("expected", "")) for s in samples]
    actual_texts = [str(s.get("actual", "")) for s in samples if "actual" in s]
    expected_chars = sum(int(s.get("expectedChars", len(str(s.get("expected", ""))))) for s in samples)
    actual_chars = sum(
        int(s.get("actualChars", len(str(s.get("actual", "")))))
        for s in samples
        if "actual" in s or "actualChars" in s
    )
    expected_utf8 = sum(
        int(s.get("expectedUtf8Bytes", len(str(s.get("expected", "")).encode("utf-8"))))
        for s in samples
    )
    actual_utf8 = sum(
        int(s.get("actualUtf8Bytes", len(str(s.get("actual", "")).encode("utf-8"))))
        for s in samples
        if "actual" in s or "actualUtf8Bytes" in s
    )
    joined_actual = "\n".join(actual_texts).encode("utf-8") if actual_texts else b""
    joined_expected = "\n".join(expected_texts).encode("utf-8") if expected_texts else b""
    actual_gzip = len(gzip.compress(joined_actual)) if joined_actual else 0
    expected_gzip = len(gzip.compress(joined_expected)) if joined_expected else 0
    total_png = sum(int(s.get("imageBytes", 0)) for s in samples)
    return {
        "count": len(samples),
        "expected_chars": expected_chars,
        "actual_chars": actual_chars,
        "expected_utf8": expected_utf8,
        "actual_utf8": actual_utf8,
        "expected_gzip": expected_gzip,
        "actual_gzip": actual_gzip,
        "total_png": total_png,
    }


def format_ratio(num: float, den: float) -> str:
    if den <= 0:
        return "—"
    return f"{num / den:.2f}x"


def print_short_vs_long_comparison(
    mlkit_short: dict,
    short_unique: dict,
    mlkit_long: dict,
    baseline_all_hosts: set[str],
) -> None:
    long_unique = print_unique_host_table(
        "ML Kit 固有ホストの通信 — 長文シナリオ（mlkit-long vs Baseline 不在ホスト）",
        mlkit_long,
        baseline_all_hosts,
    )

    short_txt = summarize_samples_text(mlkit_short.get("samples", []))
    long_txt = summarize_samples_text(mlkit_long.get("samples", []))

    short_flush_tls = short_unique["flush_total"]
    long_flush_tls = long_unique["flush_total"]
    short_all_tls = short_unique["ocr_post_total"]
    long_all_tls = long_unique["ocr_post_total"]

    delta_chars = long_txt["actual_chars"] - short_txt["actual_chars"]
    delta_utf8 = long_txt["actual_utf8"] - short_txt["actual_utf8"]
    delta_gzip = long_txt["actual_gzip"] - short_txt["actual_gzip"]
    delta_flush_tls = long_flush_tls - short_flush_tls
    delta_all_tls = long_all_tls - short_all_tls

    def format_host_breakdown(by_host: dict[str, int]) -> str:
        if not by_host:
            return "—"
        return "<br>".join(f"{h}: {b} B" for h, b in by_host.items())

    print("\n### 短文 vs 長文 比較（認識文章が送信されていないかの補強確認）\n")
    print(
        "| 項目 | 短文 (`mlkit`) | 長文 (`mlkit-long`) | 差分（長文 − 短文） | 倍率（長文 / 短文） |"
    )
    print("| --- | ---: | ---: | ---: | ---: |")
    print(
        f"| テスト画像枚数（OCR 呼出回数） | {short_txt['count']} | {long_txt['count']} | "
        f"{long_txt['count'] - short_txt['count']:+d} | "
        f"{format_ratio(long_txt['count'], short_txt['count'])} |"
    )
    print(
        f"| 正解文字数 | {short_txt['expected_chars']} | {long_txt['expected_chars']} | "
        f"{long_txt['expected_chars'] - short_txt['expected_chars']:+d} | "
        f"{format_ratio(long_txt['expected_chars'], short_txt['expected_chars'])} |"
    )
    print(
        f"| 認識文字数 | {short_txt['actual_chars']} | {long_txt['actual_chars']} | "
        f"{delta_chars:+d} | {format_ratio(long_txt['actual_chars'], short_txt['actual_chars'])} |"
    )
    print(
        f"| 認識テキスト UTF-8 (B) | {short_txt['actual_utf8']} | {long_txt['actual_utf8']} | "
        f"{delta_utf8:+d} | {format_ratio(long_txt['actual_utf8'], short_txt['actual_utf8'])} |"
    )
    print(
        f"| 認識テキスト gzip 圧縮 (B) | {short_txt['actual_gzip']} | {long_txt['actual_gzip']} | "
        f"{delta_gzip:+d} | {format_ratio(long_txt['actual_gzip'], short_txt['actual_gzip'])} |"
    )
    print(
        f"| テスト画像 PNG 合計 (B) | {short_txt['total_png']} | {long_txt['total_png']} | "
        f"{long_txt['total_png'] - short_txt['total_png']:+d} | "
        f"{format_ratio(long_txt['total_png'], short_txt['total_png'])} |"
    )
    print(
        f"| **OCR 後フラッシュ区間 固有ホスト TLS AppData (B)** | **{short_flush_tls}** | **{long_flush_tls}** | "
        f"**{delta_flush_tls:+d}** | **{format_ratio(long_flush_tls, short_flush_tls)}** |"
    )
    print(
        f"| OCR 後フラッシュ区間 固有ホスト内訳 | {format_host_breakdown(short_unique['flush_by_host'])} | "
        f"{format_host_breakdown(long_unique['flush_by_host'])} | — | — |"
    )
    print(
        f"| **ocr-test + OCR 後合計 固有ホスト TLS AppData (B)** | **{short_all_tls}** | **{long_all_tls}** | "
        f"**{delta_all_tls:+d}** | **{format_ratio(long_all_tls, short_all_tls)}** |"
    )
    if delta_utf8 > 0:
        ratio_utf8 = delta_flush_tls / delta_utf8
        ratio_gzip = (delta_flush_tls / delta_gzip) if delta_gzip > 0 else 0.0
        print(
            f"| 固有ホスト TLS AppData 増分 / 認識テキスト増分 | — | — | "
            f"{ratio_utf8:+.3f} B/UTF-8 B（対 gzip: {ratio_gzip:+.3f} B/B） | — |"
        )

    print(
        "\n> **解釈の注意（結論は断定しない）**:\n"
        "> - 本比較では OCR 呼び出し回数を揃えたうえで、認識テキスト量を大幅に増やした場合に "
        "ML Kit 固有ホスト（Baseline 不在の DNS / SNI）宛の TLS AppData 量が認識文字数・圧縮テキストサイズに比例して増えるかを観測しています。\n"
        "> - 認識テキスト量（UTF-8 / gzip 圧縮後）の大幅な増加に対して固有ホスト宛 TLS AppData の増加がごく小さい、またはほぼ横ばいである場合、"
        "認識文章本文そのものは送信されていない（固定的な利用統計・メトリクス中心である）ことを支持する有力な状況証拠となります。\n"
        "> - 逆に、固有ホスト宛 TLS AppData が認識テキスト量（特に gzip 圧縮サイズ）に匹敵する規模で増加している場合は、"
        "認識文字列または文字数・ブロック数に依存するデータが含まれている可能性があるため要調査となります。\n"
        "> - いずれの場合も TLS 通信は暗号化されておりペイロード本文を直接復号・検証したものではないため、"
        "本表のみで送信内容の有無を断定することはできません（バッチ送信タイミングの揺らぎ、再送、圧縮効率、別エミュレータ起動間の差異、保持期間外の遅延送信などの影響も考慮が必要です）。"
    )


def print_size_comparison(samples: list[dict], window_rows: list[dict], baseline_rows: list[dict] | None = None) -> None:
    print("\n### テスト画像・認識文章サイズと Google 宛送信量の比較（補助情報）\n")
    if samples:
        total_png = sum(int(s.get("imageBytes", 0)) for s in samples)
        total_rgba = sum(int(s.get("rawRgbaBytes", 0)) for s in samples)
        total_expected_utf8 = sum(
            int(s.get("expectedUtf8Bytes", len(str(s.get("expected", "")).encode("utf-8"))))
            for s in samples
        )
        total_actual_utf8 = sum(
            int(s.get("actualUtf8Bytes", len(str(s.get("actual", "")).encode("utf-8"))))
            for s in samples
            if "actual" in s or "actualUtf8Bytes" in s
        )
        has_png = any("imageBytes" in s for s in samples)

        print("| テスト入力 | PNG (B) | 非圧縮 RGBA (B) | テキスト UTF-8 (B) |")
        print("| --- | ---: | ---: | ---: |")
        for s in samples:
            png_cell = str(s["imageBytes"]) if "imageBytes" in s else "未記録"
            rgba_cell = str(s["rawRgbaBytes"]) if "rawRgbaBytes" in s else "未記録"
            exp_b = int(s.get("expectedUtf8Bytes", len(str(s.get("expected", "")).encode("utf-8"))))
            act_b = s.get("actualUtf8Bytes")
            if act_b is None and "actual" in s:
                act_b = len(str(s["actual"]).encode("utf-8"))
            txt_cell = f"正解 {exp_b} / 認識 {act_b}" if act_b is not None else f"正解 {exp_b}"
            print(f"| {s.get('id', '?')} | {png_cell} | {rgba_cell} | {txt_cell} |")
        tot_png_cell = str(total_png) if has_png else "未記録"
        tot_rgba_cell = str(total_rgba) if total_rgba else "未記録"
        tot_txt_cell = (
            f"正解 {total_expected_utf8} / 認識 {total_actual_utf8}"
            if total_actual_utf8
            else f"正解 {total_expected_utf8}"
        )
        print(f"| **合計（{len(samples)} 枚）** | **{tot_png_cell}** | **{tot_rgba_cell}** | **{tot_txt_cell}** |\n")
    else:
        print("※ test.log からテスト画像サイズ記録（OCR_POC_SAMPLE）が取得できませんでした。\n")

    ocr_only = sum_windows(window_rows, {"ocr-test"})
    ocr_and_post = sum_windows(window_rows, {"ocr-test"} | POST_OCR_WINDOWS)

    if baseline_rows is None:
        print("| 対象区間 | Google 宛送信フレーム長 (B) | Google 宛 TLS AppData (B) | 全外部宛送信フレーム長 (B) | 全外部宛 TLS AppData (B) |")
        print("| --- | ---: | ---: | ---: | ---: |")
        print(
            f"| ocr-test のみ | {ocr_only['google_bytes']} | {ocr_only['google_tls_app_data_bytes']} | "
            f"{ocr_only['external_bytes']} | {ocr_only['external_tls_app_data_bytes']} |"
        )
        print(
            f"| ocr-test + OCR 後（JobScheduler 強制・待機・force-stop 含む） | {ocr_and_post['google_bytes']} | "
            f"{ocr_and_post['google_tls_app_data_bytes']} | {ocr_and_post['external_bytes']} | "
            f"{ocr_and_post['external_tls_app_data_bytes']} |"
        )
    else:
        base_ocr = sum_windows(baseline_rows, {"ocr-test"})
        base_all = sum_windows(baseline_rows, {"ocr-test"} | POST_OCR_WINDOWS)
        print(
            "| 対象区間 | ML Kit Google 宛 (B) | Baseline Google 宛 (B) | 差分 (B) | "
            "ML Kit Google TLS AppData (B) | Baseline Google TLS AppData (B) | TLS AppData 差分 (B) |"
        )
        print("| --- | ---: | ---: | ---: | ---: | ---: | ---: |")
        for label, m, b in (
            ("ocr-test のみ", ocr_only, base_ocr),
            ("ocr-test + OCR 後合計", ocr_and_post, base_all),
        ):
            print(
                f"| {label} | {m['google_bytes']} | {b['google_bytes']} | {m['google_bytes'] - b['google_bytes']:+d} | "
                f"{m['google_tls_app_data_bytes']} | {b['google_tls_app_data_bytes']} | "
                f"{m['google_tls_app_data_bytes'] - b['google_tls_app_data_bytes']:+d} |"
            )

    print(
        "\n> **注意（暗号化通信の限界）**: Google 宛の HTTPS/TLS 通信は暗号化されており、pcap から送信ペイロードの中身自体は確認できません。"
        "この送信量比較は画像・認識文章が外部送信されていないことの**補助的な状況証拠に過ぎず、決定的な証拠ではありません**。"
    )


def traffic_report(
    directory: Path,
    mode: str | None = None,
    variant: str | None = None,
    strict_coverage: bool = True,
) -> int:
    data = analyze_directory(directory, mode=mode, variant=variant, strict_coverage=strict_coverage)
    pcap = data["pcap"]
    tshark = data["tshark"]

    print(f"- バリアント: `{data['variant']}` / ネットワーク: `{data['mode']}`")
    print("- 送信元（ゲストの観測アドレス）: " + (", ".join(data["guest_sources"]) or "なし"))
    if pcap["min_ts"] is not None and pcap["max_ts"] is not None:
        span = pcap["max_ts"] - pcap["min_ts"]
        print(
            f"- pcap 範囲: `{pcap['min_ts']:.3f}` 〜 `{pcap['max_ts']:.3f}`"
            f"（{span:.1f} 秒 / {pcap['packet_count']} パケット / {pcap['file_size']} B / truncated={pcap['truncated']}）"
        )
    else:
        print(f"- pcap 範囲: パケット 0 件（{pcap['file_size']} B / truncated={pcap['truncated']}）")
    if data.get("probes"):
        probe_parts = []
        for key, label in (("start", "開始"), ("end", "終了")):
            p = data["probes"].get(key)
            if p and p.get("found"):
                probe_parts.append(
                    f"{label}=OK({p['kind']}:{p['target']}, offset={p['offset_from_window_start_sec']:+.2f}s)"
                )
            elif p:
                probe_parts.append(f"{label}=NG")
        if probe_parts:
            print("- キャプチャプローブ: " + " / ".join(probe_parts))
    if tshark["ok"]:
        print(f"- tshark 生データ: `{tshark['file']}`（`-T fields` 全フレーム出力）＋ `packets-raw.tsv`")
    elif tshark["available"]:
        print(f"- tshark 生データ: 取得失敗（`{tshark['error']}`）。純 Python 解析 `packets-raw.tsv` を使用。")
    else:
        print("- tshark 生データ: ローカル環境に `tshark` なし。純 Python pcap パーサ出力 `packets-raw.tsv` を使用。")

    print("\nフレーム長の合計と TLS Application Data レコード長（ContentType=23）の合計。OS・GMS のバックグラウンド通信を含む。\n")
    print(
        "| 区間 | 秒数 | 送信フレーム | 送信バイト | TLS AppData (B) | Google 宛送信 (B / TLS AppData) | "
        "DNS クエリ名 | TLS SNI | 宛先 IP |"
    )
    print("| --- | ---: | ---: | ---: | ---: | ---: | --- | --- | --- |")
    for row in data["windows"]:
        g_cell = f"{row['google_bytes']} / {row['google_tls_app_data_bytes']}"
        print(
            f"| {row['name']} | {row['duration_sec']:.1f} | {row['frames']} | {row['bytes']} | "
            f"{row['tls_app_data_bytes']} | {g_cell} | {format_list(row['dns'])} | "
            f"{format_list(row['sni'])} | {format_list(row['ips'])} |"
        )

    if model := data["model_install"]:
        print("\n### 初回モデル取得\n")
        print(f"- SDK の取得予定サイズ（B）: {model['sdk_total_download_bytes'] or '観測なし'}")
        print("\n| 接続先 IP | DNS / TLS SNI の候補 | 受信 (B) | 送信 (B) |")
        print("| --- | --- | ---: | ---: |")
        for peer in model["peers"]:
            rx, tx = peer["bytes"]
            print(f"| {peer['ip']} | {format_list(peer['hosts'])} | {rx} | {tx} |")
        print("\n| パッケージ | UID | 受信差分 (B) | 送信差分 (B) |")
        print("| --- | ---: | ---: | ---: |")
        for row in model["uids"]:
            rx, tx = row["delta"] if row["delta"] is not None else ("未確認", "未確認")
            print(f"| {row['package']} | {row['uid']} | {rx} | {tx} |")
        print("\npcap の IP 別通信と netstats の UID 別累計は粒度が異なり、個々の接続先を UID に直接ひも付けられません。")
        print("UID の値には同じ区間のバックグラウンド通信も含まれます。")

    print_size_comparison(data["samples"], data["windows"])

    if data.get("notes"):
        print("\n### 観測メモ\n")
        for note in data["notes"]:
            print(f"- {note}")

    if data["errors"]:
        print("\n### 検証エラー\n")
        for err in data["errors"]:
            print(f"- **FAIL**: {err}")
        return 1
    print("\n### カバレッジ・整合性検証: PASS")
    return 0


def load_or_analyze(directory: Path) -> dict:
    json_path = directory / "traffic.json"
    if json_path.exists():
        data = json.loads(json_path.read_text(encoding="utf-8"))
        if data.get("schema_version") == REPORT_SCHEMA_VERSION or not (directory / "emulator.pcap").exists():
            return data
    return analyze_directory(directory, strict_coverage=True)


def diff_report(mlkit_dir: Path, baseline_dir: Path, long_dir: Path | None = None) -> int:
    mlkit = load_or_analyze(mlkit_dir)
    baseline = load_or_analyze(baseline_dir)
    mlkit_long = load_or_analyze(long_dir) if long_dir is not None else None

    m_by_key = {row["key"]: row for row in mlkit["windows"] if not row.get("is_outside")}
    b_by_key = {row["key"]: row for row in baseline["windows"] if not row.get("is_outside")}

    ordered_keys: list[str] = []
    for row in mlkit["windows"] + baseline["windows"]:
        if row.get("is_outside"):
            continue
        if row["key"] not in ordered_keys:
            ordered_keys.append(row["key"])

    print("## ML Kit 有効 vs ベースライン（ML Kit 無効）通信差分\n")
    print(
        f"- ML Kit 短文 (`{mlkit['mode']}`): pcap {mlkit['pcap']['packet_count']} packets, "
        f"errors={len(mlkit.get('errors', []))}"
    )
    if mlkit_long is not None:
        print(
            f"- ML Kit 長文 (`{mlkit_long['mode']}`): pcap {mlkit_long['pcap']['packet_count']} packets, "
            f"errors={len(mlkit_long.get('errors', []))}"
        )
    print(
        f"- Baseline (`{baseline['mode']}`): pcap {baseline['pcap']['packet_count']} packets, "
        f"errors={len(baseline.get('errors', []))}\n"
    )
    print(
        "| 区間 | ML Kit 送信 (B) | Baseline 送信 (B) | 差分 (B) | "
        "ML Kit TLS AppData (B) | Baseline TLS AppData (B) | TLS AppData 差分 (B) | "
        "ML Kit のみ DNS / SNI | ML Kit のみ宛先 IP |"
    )
    print("| --- | ---: | ---: | ---: | ---: | ---: | ---: | --- | --- |")

    empty = {
        "bytes": 0,
        "tls_app_data_bytes": 0,
        "dns": [],
        "sni": [],
        "ips": [],
    }
    for key in ordered_keys:
        m = m_by_key.get(key, empty)
        b = b_by_key.get(key, empty)
        new_hosts = sorted((set(m["dns"]) | set(m["sni"])) - (set(b["dns"]) | set(b["sni"])) - PROBE_DOMAINS)
        new_ips = sorted(set(m["ips"]) - set(b["ips"]))
        print(
            f"| {key} | {m['bytes']} | {b['bytes']} | {m['bytes'] - b['bytes']:+d} | "
            f"{m['tls_app_data_bytes']} | {b['tls_app_data_bytes']} | "
            f"{m['tls_app_data_bytes'] - b['tls_app_data_bytes']:+d} | "
            f"{format_list(new_hosts)} | {format_list(new_ips)} |"
        )

    m_ocr_post = sum_windows(mlkit["windows"], {"ocr-test"} | POST_OCR_WINDOWS)
    b_ocr_post = sum_windows(baseline["windows"], {"ocr-test"} | POST_OCR_WINDOWS)
    all_new_hosts = sorted(
        (set(m_ocr_post["dns"]) | set(m_ocr_post["sni"]))
        - (set(b_ocr_post["dns"]) | set(b_ocr_post["sni"]))
        - PROBE_DOMAINS
    )
    all_new_ips = sorted(set(m_ocr_post["ips"]) - set(b_ocr_post["ips"]))
    print(
        f"| **ocr-test + OCR 後合計** | **{m_ocr_post['bytes']}** | **{b_ocr_post['bytes']}** | "
        f"**{m_ocr_post['bytes'] - b_ocr_post['bytes']:+d}** | "
        f"**{m_ocr_post['tls_app_data_bytes']}** | **{b_ocr_post['tls_app_data_bytes']}** | "
        f"**{m_ocr_post['tls_app_data_bytes'] - b_ocr_post['tls_app_data_bytes']:+d}** | "
        f"{format_list(all_new_hosts)} | {format_list(all_new_ips)} |"
    )

    baseline_all_hosts = collect_all_hosts(baseline)
    short_unique = print_unique_host_table(
        "ML Kit 固有ホストの通信（ML Kit 有効 run にあって Baseline 全区間に無い DNS / SNI）",
        mlkit,
        baseline_all_hosts,
    )

    if mlkit_long is not None:
        print_short_vs_long_comparison(mlkit, short_unique, mlkit_long, baseline_all_hosts)

    samples = mlkit.get("samples") or baseline.get("samples") or []
    print_size_comparison(samples, mlkit["windows"], baseline["windows"])

    failed = bool(
        mlkit.get("errors")
        or baseline.get("errors")
        or (mlkit_long is not None and mlkit_long.get("errors"))
    )
    if failed:
        print("\n### 注意: 元レポートにカバレッジ検証エラーが含まれています\n")
        sources_list = [("ML Kit", mlkit.get("errors", [])), ("Baseline", baseline.get("errors", []))]
        if mlkit_long is not None:
            sources_list.append(("ML Kit 長文", mlkit_long.get("errors", [])))
        for label, errs in sources_list:
            for err in errs:
                print(f"- [{label}] {err}")
    return int(failed)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="OCR PoC CER & traffic reporter")
    subparsers = parser.add_subparsers(dest="report", required=True)

    p_cer = subparsers.add_parser("cer", help="Compute CER from test.log")
    p_cer.add_argument("path", type=Path)

    p_traffic = subparsers.add_parser("traffic", help="Analyze emulator.pcap and windows.tsv")
    p_traffic.add_argument("path", type=Path)
    p_traffic.add_argument("--mode", choices=("online", "offline"), default=None)
    p_traffic.add_argument("--variant", choices=("mlkit", "mlkit-long", "baseline"), default=None)
    p_traffic.add_argument("--no-strict-coverage", action="store_true")

    p_diff = subparsers.add_parser("diff", help="Diff ML Kit online vs Baseline online")
    p_diff.add_argument("mlkit_dir", type=Path)
    p_diff.add_argument("baseline_dir", type=Path)
    p_diff.add_argument("--long-dir", type=Path, default=None, help="Optional ML Kit long-text online artifact dir")

    args = parser.parse_args(argv)
    if args.report == "cer":
        return accuracy(args.path)
    if args.report == "traffic":
        return traffic_report(
            args.path,
            mode=args.mode,
            variant=args.variant,
            strict_coverage=not args.no_strict_coverage,
        )
    return diff_report(args.mlkit_dir, args.baseline_dir, long_dir=args.long_dir)


if __name__ == "__main__":
    raise SystemExit(main())
