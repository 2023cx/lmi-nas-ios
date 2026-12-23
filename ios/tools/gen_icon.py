#!/usr/bin/env python3
"""生成 iOS AppIcon（1024x1024，无 alpha，纯标准库）。

图形：蓝色对角渐变底 + 白色云朵 + 云下三个运行指示点。
运行：python ios/tools/gen_icon.py
"""
import os
import struct
import sys
import zlib

W = H = 1024
SS = 2  # 每像素 2x2 超采样

TOP = (0x1D, 0x4E, 0xD8)
BOT = (0x4C, 0x8D, 0xFF)


def lerp(a, b, t):
    return a + (b - a) * t


def bg(x, y):
    t = (x / W + y / H) / 2.0
    return (int(lerp(TOP[0], BOT[0], t)),
            int(lerp(TOP[1], BOT[1], t)),
            int(lerp(TOP[2], BOT[2], t)))


def rrect_sdf(px, py, x0, y0, x1, y1, r):
    cx, cy = (x0 + x1) / 2, (y0 + y1) / 2
    hx, hy = (x1 - x0) / 2 - r, (y1 - y0) / 2 - r
    dx = abs(px - cx) - hx
    dy = abs(py - cy) - hy
    ox, oy = max(dx, 0), max(dy, 0)
    return (ox * ox + oy * oy) ** 0.5 + min(max(dx, dy), 0) - r


def circle_sdf(px, py, cx, cy, r):
    return ((px - cx) ** 2 + (py - cy) ** 2) ** 0.5 - r


def cloud_sdf(px, py):
    """云朵 = 圆角矩形 + 三个圆 的并集（取最小距离）"""
    parts = [
        rrect_sdf(px, py, 0.300, 0.445, 0.700, 0.588, 0.070),
        circle_sdf(px, py, 0.375, 0.455, 0.072),
        circle_sdf(px, py, 0.500, 0.418, 0.105),
        circle_sdf(px, py, 0.625, 0.458, 0.070),
    ]
    return min(parts)


def bars_sdf(px, py):
    """云里挖三条横杠，像服务器面板"""
    parts = []
    for cy in (0.470, 0.512, 0.554):
        parts.append(rrect_sdf(px, py, 0.405, cy - 0.010, 0.595, cy + 0.010, 0.010))
    return min(parts)


def coverage(nx, ny, fn):
    step = 1.0 / W
    hit = 0
    for sy in range(SS):
        for sx in range(SS):
            x = nx + (sx + 0.5) * step / SS
            y = ny + (sy + 0.5) * step / SS
            if fn(x, y) <= 0:
                hit += 1
    return hit / (SS * SS)


def build():
    rows = []
    for py in range(H):
        y = py / H
        row = bytearray()
        for px in range(W):
            x = px / W
            r, g, b = bg(px, py)
            if 0.25 < x < 0.75 and 0.28 < y < 0.72:
                cov = coverage(x, y, cloud_sdf)
                if cov > 0:
                    cut = coverage(x, y, bars_sdf)
                    solid = cov * (1.0 - cut)
                    if solid > 0:
                        r = int(lerp(r, 255, solid))
                        g = int(lerp(g, 255, solid))
                        b = int(lerp(b, 255, solid))
            row += bytes((r, g, b))
        rows.append(bytes(row))
        if py % 128 == 0:
            print("  %d/%d" % (py, H), file=sys.stderr)
    return rows


def write_png(path, rows):
    raw = b"".join(b"\x00" + r for r in rows)

    def chunk(tag, data):
        c = struct.pack(">I", len(data)) + tag + data
        return c + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)

    ihdr = struct.pack(">IIBBBBB", W, H, 8, 2, 0, 0, 0)  # 8bit RGB
    png = (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr) +
           chunk(b"IDAT", zlib.compress(raw, 9)) + chunk(b"IEND", b""))
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "wb") as f:
        f.write(png)
    print("wrote %s (%d KB)" % (path, len(png) // 1024))


if __name__ == "__main__":
    out = sys.argv[1] if len(sys.argv) > 1 else os.path.join(
        os.path.dirname(__file__), "..", "PalNas", "Resources",
        "Assets.xcassets", "AppIcon.appiconset", "icon-1024.png")
    write_png(os.path.abspath(out), build())
