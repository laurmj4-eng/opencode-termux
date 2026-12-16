#!/usr/bin/env python3
"""Full-frame PNG inspector for UI screenshots.

Why this exists: a fixed color filter silently misses UI elements. The tab
work spinner renders around #f0b080 (blue channel 128), so a "yellow = blue
< 110" filter reported zero pixels for it. This tool scans the WHOLE frame,
clusters every saturated pixel, and reports bbox + center + color per cluster.
Nothing is filtered by hue, so an amber/orange/green/blue element cannot be
skipped just because it is not the expected color.

Usage:
  python3 tools/screen-scan.py scan SHOT.png [--min-size 8] [--limit N] [--json]
  python3 tools/screen-scan.py crop SHOT.png OUT.png X0 Y0 X1 Y1 [--scale N]

Protocol for screenshots: read the full PNG first, scan the full frame,
then crop only a bbox the scanner reported.
"""
from __future__ import annotations

import argparse
import json
import struct
import sys
import zlib


def read_png(path: str):
    data = open(path, "rb").read()
    if data[:8] != b"\x89PNG\r\n\x1a\n":
        raise SystemExit(f"{path}: not a PNG")
    pos = 8
    idat = []
    w = h = bd = ct = None
    while pos < len(data):
        ln = struct.unpack(">I", data[pos:pos + 4])[0]
        typ = data[pos + 4:pos + 8]
        ch = data[pos + 8:pos + 8 + ln]
        pos += 12 + ln
        if typ == b"IHDR":
            w, h, bd, ct, comp, filt, inter = struct.unpack(">IIBBBBB", ch)
        elif typ == b"IDAT":
            idat.append(ch)
        elif typ == b"IEND":
            break
    if bd != 8:
        raise SystemExit(f"{path}: bit depth {bd} unsupported (need 8)")
    if inter:
        raise SystemExit(f"{path}: interlaced PNG unsupported")
    if ct not in (0, 2, 4, 6):
        raise SystemExit(f"{path}: color type {ct} unsupported (need gray/RGB/RGBA)")
    raw = zlib.decompress(b"".join(idat))
    bpp = {0: 1, 2: 3, 4: 2, 6: 4}[ct]
    stride = w * bpp
    prev = bytearray(stride)
    out = bytearray()
    i = 0
    for _ in range(h):
        f = raw[i]
        i += 1
        row = bytearray(raw[i:i + stride])
        i += stride
        if f == 1:
            for x in range(bpp, stride):
                row[x] = (row[x] + row[x - bpp]) & 255
        elif f == 2:
            for x in range(stride):
                row[x] = (row[x] + prev[x]) & 255
        elif f == 3:
            for x in range(stride):
                a = row[x - bpp] if x >= bpp else 0
                row[x] = (row[x] + ((a + prev[x]) >> 1)) & 255
        elif f == 4:
            for x in range(stride):
                a = row[x - bpp] if x >= bpp else 0
                b = prev[x]
                c = prev[x - bpp] if x >= bpp else 0
                p = a + b - c
                pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
                pr = a if (pa <= pb and pa <= pc) else (b if pb <= pc else c)
                row[x] = (row[x] + pr) & 255
        out += row
        prev = row
    return w, h, bpp, out


def write_png(path: str, w: int, h: int, rows: bytes) -> None:
    def chunk(t: bytes, d: bytes) -> bytes:
        return struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d) & 0xFFFFFFFF)

    png = (
        b"\x89PNG\r\n\x1a\n"
        + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0))
        + chunk(b"IDAT", zlib.compress(rows, 9))
        + chunk(b"IEND", b"")
    )
    open(path, "wb").write(png)


def saturated(r: int, g: int, b: int) -> bool:
    hi = max(r, g, b)
    return hi >= 60 and (hi - min(r, g, b)) >= 24


def scan(path: str, min_size: int):
    w, h, bpp, px = read_png(path)
    pixels = []
    for y in range(h):
        base = y * w * bpp
        for x in range(w):
            p = base + x * bpp
            r, g, b = px[p], px[p + 1], px[p + 2]
            if saturated(r, g, b):
                pixels.append((x, y))
    pset = set(pixels)
    seen = set()
    clusters = []
    offsets = [(dx, dy) for dx in (-2, -1, 0, 1, 2) for dy in (-2, -1, 0, 1, 2)]
    for pt in pixels:
        if pt in seen:
            continue
        stack = [pt]
        seen.add(pt)
        members = []
        while stack:
            cx, cy = stack.pop()
            members.append((cx, cy))
            for dx, dy in offsets:
                q = (cx + dx, cy + dy)
                if q in pset and q not in seen:
                    seen.add(q)
                    stack.append(q)
        if len(members) < min_size:
            continue
        xs = [m[0] for m in members]
        ys = [m[1] for m in members]
        sr = sg = sb = 0
        for mx, my in members:
            p = (my * w + mx) * bpp
            sr += px[p]
            sg += px[p + 1]
            sb += px[p + 2]
        n = len(members)
        clusters.append({
            "n": n,
            "x": [min(xs), max(xs)],
            "y": [min(ys), max(ys)],
            "center": [(min(xs) + max(xs)) // 2, (min(ys) + max(ys)) // 2],
            "color": "#%02x%02x%02x" % (sr // n, sg // n, sb // n),
        })
    clusters.sort(key=lambda c: c["n"], reverse=True)
    return w, h, len(pixels), clusters


def cmd_scan(args) -> int:
    w, h, total, clusters = scan(args.png, args.min_size)
    shown = clusters if args.limit <= 0 else clusters[:args.limit]
    if args.json:
        print(json.dumps({"width": w, "height": h, "saturated_px": total,
                          "clusters_total": len(clusters), "clusters": shown}))
        return 0
    suffix = "" if len(shown) == len(clusters) else f" (showing top {len(shown)})"
    print(f"frame {w}x{h}  saturated_px {total}  clusters {len(clusters)}{suffix}")
    for c in shown:
        print(
            f"n={c['n']:<5} x={c['x'][0]}..{c['x'][1]}  y={c['y'][0]}..{c['y'][1]}"
            f"  center=({c['center'][0]},{c['center'][1]})  color={c['color']}"
        )
    return 0


def cmd_crop(args) -> int:
    w, h, bpp, px = read_png(args.png)
    x0, y0, x1, y1 = args.box
    x0 = max(0, min(x0, w)); x1 = max(0, min(x1, w))
    y0 = max(0, min(y0, h)); y1 = max(0, min(y1, h))
    cw = (x1 - x0) * args.scale
    ch = (y1 - y0) * args.scale
    rows = b""
    for y in range(y0, y1):
        base = y * w * bpp
        line = bytearray()
        for x in range(x0, x1):
            p = base + x * bpp
            line += bytes(px[p:p + 3]) * args.scale
        line = bytes(line)
        for _ in range(args.scale):
            rows += b"\x00" + line
    write_png(args.out, cw, ch, rows)
    print(f"{args.out} {cw}x{ch} from {args.png} ({w}x{h})")
    return 0


def main() -> int:
    ap = argparse.ArgumentParser(description="Full-frame screenshot scanner")
    sub = ap.add_subparsers(dest="cmd", required=True)

    s = sub.add_parser("scan", help="report every saturated cluster in the full frame")
    s.add_argument("png")
    s.add_argument("--min-size", type=int, default=8)
    s.add_argument("--limit", type=int, default=0, help="truncate to top N (0 = all)")
    s.add_argument("--json", action="store_true")
    s.set_defaults(fn=cmd_scan)

    c = sub.add_parser("crop", help="crop a region (use a bbox from scan)")
    c.add_argument("png")
    c.add_argument("out")
    c.add_argument("box", nargs=4, type=int, metavar=("X0", "Y0", "X1", "Y1"))
    c.add_argument("--scale", type=int, default=1)
    c.set_defaults(fn=cmd_crop)

    args = ap.parse_args()
    return args.fn(args)


if __name__ == "__main__":
    sys.exit(main())
