#!/usr/bin/env python3
"""Unprivileged UDP port probe for Termux / Android.

Android denies CAP_NET_RAW to app UIDs, so `nmap -sU` cannot run. This probe
uses ordinary connected SOCK_DGRAM sockets, which need no privileges:

  * a UDP reply arrives            -> open
  * ICMP port unreachable arrives  -> closed   (connect()ed socket error)
  * nothing arrives in time        -> open|filtered

It is the same state model nmap documents for -sU, minus raw-packet control and
UDP version detection. Protocol-specific payloads are sent to a few common
ports (DNS, NTP, SSDP, mDNS) to raise the response rate.

Usage:
  termux-udp-scan.py --hosts 127.0.0.1 [--ports 53,161,1000-1010] [--top 50]
                     [--timeout 1.0] [--concurrency 200]

Output is nmap-shaped:
  PORT      STATE         SERVICE
  53/udp    open          domain
"""

from __future__ import annotations

import argparse
import asyncio
import errno
import re
import socket
import sys

# A pragmatic subset of nmap's top UDP ports used when -p is absent.
DEFAULT_PORTS = [
    53, 67, 68, 69, 111, 123, 135, 137, 138, 161, 162, 389, 445, 500, 514,
    520, 631, 996, 1025, 1026, 1027, 1028, 1029, 1434, 1645, 1646, 1701,
    1718, 1719, 1812, 1813, 1900, 2000, 2049, 2222, 3283, 3456, 3703, 4444,
    4500, 5060, 5353, 5355, 5632, 9200, 10000, 17185, 20031, 30718, 31337,
    32768, 32769, 32771, 32815, 49181, 49182, 49185, 49186, 49188, 49190,
    49191, 49192, 49193, 49194, 49200, 49201, 65024,
]

DNS_QUERY = (
    b"\x00\x00\x01\x00\x00\x01\x00\x00\x00\x00\x00\x00"
    b"\x07example\x03com\x00\x00\x01\x00\x01"
)
NTP_QUERY = b"\x1b" + b"\x00" * 47
SSDP_QUERY = (
    b"M-SEARCH * HTTP/1.1\r\n"
    b"HOST: 239.255.255.250:1900\r\n"
    b'MAN: "ssdp:discover"\r\n'
    b"MX: 1\r\n"
    b"ST: ssdp:all\r\n\r\n"
)
MDNS_QUERY = (
    b"\x00\x00\x00\x00\x00\x01\x00\x00\x00\x00\x00\x00"
    b"\x09_services\x07_dns-sd\x04_udp\x05local\x00\x00\x0c\x00\x01"
)

PAYLOADS = {53: DNS_QUERY, 123: NTP_QUERY, 1900: SSDP_QUERY, 5353: MDNS_QUERY}


def expand_ports(spec: str, top: int | None) -> list[int]:
    if not spec:
        ports = DEFAULT_PORTS[: top or len(DEFAULT_PORTS)]
        return sorted(set(ports))

    ports: list[int] = []
    proto = ""
    for chunk in spec.split(","):
        chunk = chunk.strip()
        if not chunk:
            continue
        match = re.match(r"^([TUS]):(.*)$", chunk, re.IGNORECASE)
        if match:
            proto = match.group(1).upper()
            chunk = match.group(2)
        if proto == "U" and chunk == "":
            continue
        if proto and proto != "U":
            continue

        if chunk == "-":
            ports.extend(range(1, 65536))
            continue
        if re.fullmatch(r"\d+", chunk):
            port = int(chunk)
            if 1 <= port <= 65535:
                ports.append(port)
            continue
        range_match = re.fullmatch(r"(\d+)-(\d*)", chunk)
        if range_match:
            start = int(range_match.group(1))
            end = int(range_match.group(2) or 65535)
            if start <= end:
                ports.extend(range(max(1, start), min(65535, end) + 1))
            continue
        try:
            ports.append(socket.getservbyname(chunk, "udp"))
        except OSError:
            print(f"[termux-udp-scan] unknown port name: {chunk}", file=sys.stderr)

    return sorted(set(port for port in ports if 1 <= port <= 65535))


def service_name(port: int) -> str:
    try:
        return socket.getservbyport(port, "udp")
    except OSError:
        return "unknown"


async def probe(host: str, port: int, timeout: float, sem: asyncio.Semaphore) -> tuple[int, str]:
    async with sem:
        loop = asyncio.get_running_loop()
        sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        sock.setblocking(False)
        try:
            sock.connect((host, port))
            await loop.sock_sendall(sock, PAYLOADS.get(port, b""))
            await asyncio.wait_for(loop.sock_recv(sock, 4096), timeout)
            return port, "open"
        except asyncio.TimeoutError:
            return port, "open|filtered"
        except ConnectionRefusedError:
            return port, "closed"
        except OSError as exc:
            if exc.errno in (errno.ECONNREFUSED, errno.ECONNRESET):
                return port, "closed"
            return port, f"error:{exc.errno}"
        finally:
            sock.close()


async def scan(host: str, ports: list[int], timeout: float, concurrency: int) -> list[tuple[int, str]]:
    sem = asyncio.Semaphore(max(1, concurrency))
    tasks = [probe(host, port, timeout, sem) for port in ports]
    return await asyncio.gather(*tasks)


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description="Unprivileged UDP port probe")
    parser.add_argument("--hosts", nargs="+", required=True)
    parser.add_argument("--ports", default="")
    parser.add_argument("--top", type=int, default=None)
    parser.add_argument("--timeout", type=float, default=1.0)
    parser.add_argument("--concurrency", type=int, default=200)
    parsed = parser.parse_args(argv)

    ports = expand_ports(parsed.ports, parsed.top)
    if not ports:
        print("[termux-udp-scan] no valid ports", file=sys.stderr)
        return 1

    print("[termux-nmap] unprivileged UDP probe (connected sockets; no CAP_NET_RAW)", file=sys.stderr)
    print("PORT      STATE         SERVICE")

    rc = 0
    for name in parsed.hosts:
        try:
            host = socket.gethostbyname(name)
        except OSError as exc:
            print(f"[termux-udp-scan] cannot resolve {name}: {exc}", file=sys.stderr)
            rc = 1
            continue

        results = asyncio.run(scan(host, ports, parsed.timeout, parsed.concurrency))
        results.sort()
        counts = {"open": 0, "closed": 0, "open|filtered": 0}
        for port, state in results:
            if state in counts:
                counts[state] += 1
            print(f"{str(port) + '/udp':<9} {state:<13} {service_name(port)}")
        print(
            f"[termux-udp-scan] {name} ({host}) ports={len(ports)} "
            f"open={counts['open']} closed={counts['closed']} "
            f"open|filtered={counts['open|filtered']}",
            file=sys.stderr,
        )
    return rc


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
