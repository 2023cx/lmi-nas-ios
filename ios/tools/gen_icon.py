#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""生成 iOS AppIcon（1024x1024，无 alpha）。

图标用的是安卓端与 Web 端同款的掌纳思 logo（`AppSplashLogo/logo.png`，
也是一张 512x512 的透明圆角图标）。iOS 的 AppIcon 必须是不透明方形 PNG，
所以这里把透明圆角外的区域用最近边缘颜色向外延伸填满，再放大到 1024，
系统自己裁圆角时正好落在延伸底色上，不会出现白边。

依赖 Pillow + numpy（本地生成一次即可，CI 构建不跑本脚本）。
运行：python ios/tools/gen_icon.py
"""
import os
import sys

import numpy as np
from PIL import Image

HERE = os.path.dirname(os.path.abspath(__file__))
ASSETS = os.path.join(HERE, "..", "PalNas", "Resources", "Assets.xcassets")
SRC = os.path.join(ASSETS, "AppSplashLogo.imageset", "logo.png")
OUT = os.path.join(ASSETS, "AppIcon.appiconset", "icon-1024.png")


def build(src, size=1024):
    im = Image.open(src).convert("RGBA")
    a = np.array(im).astype(np.float32)
    rgb = a[:, :, :3].copy()
    h, w = a.shape[:2]
    filled = a[:, :, 3] > 8

    # 把边缘颜色一圈圈向外扩散，填满圆角外透明区域（只填透明区）
    out = rgb.copy()
    while not filled.all():
        acc = np.zeros_like(out)
        cnt = np.zeros((h, w), np.float32)
        for dy in (-1, 0, 1):
            for dx in (-1, 0, 1):
                if dy == 0 and dx == 0:
                    continue
                ys = slice(max(0, dy), h + min(0, dy))
                xs = slice(max(0, dx), w + min(0, dx))
                yd = slice(max(0, -dy), h + min(0, -dy))
                xd = slice(max(0, -dx), w + min(0, -dx))
                m = filled[ys, xs]
                acc[yd, xd] += out[ys, xs] * m[:, :, None]
                cnt[yd, xd] += m
        new = (~filled) & (cnt > 0)
        if not new.any():
            break
        out[new] = acc[new] / cnt[new][:, None]
        filled |= new

    return Image.fromarray(np.clip(out, 0, 255).astype(np.uint8), "RGB").resize(
        (size, size), Image.LANCZOS)


def main():
    out = sys.argv[1] if len(sys.argv) > 1 else OUT
    icon = build(os.path.abspath(SRC))
    icon.save(os.path.abspath(out), optimize=True)
    print("wrote %s (%dx%d %s, %d KB)" % (
        out, icon.size[0], icon.size[1], icon.mode,
        os.path.getsize(out) // 1024))


if __name__ == "__main__":
    main()
