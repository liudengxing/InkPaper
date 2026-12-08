#!/usr/bin/env python3
"""给发布页生成标题衬线字体子集。

页面只在 h1/h2/h3 与少量 strong 上用衬线体，全量思源宋体有 12MB，
所以按页面里实际出现的字裁一份 woff2。改动标题文案后重新跑一次：

    python scripts/subset_landing_serif.py
"""

from __future__ import annotations

import re
import sys
from pathlib import Path

from fontTools import subset
from fontTools.ttLib import TTFont

ROOT = Path(__file__).resolve().parent.parent
SOURCE = ROOT / "assets" / "fonts" / "SourceHanSerifCN-Bold.otf"
TARGET = ROOT / "github pages" / "assets" / "serif.woff2"
INDEX = ROOT / "github pages" / "index.html"

SERIF_TAGS = re.compile(r"<(h1|h2|h3|strong)\b[^>]*>(.*?)</\1>", re.S | re.I)
TAG = re.compile(r"<[^>]+>")


def collect_chars() -> str:
    html = INDEX.read_text("utf-8")
    chars = set()
    for _, inner in SERIF_TAGS.findall(html):
        chars.update(TAG.sub("", inner))
    # 衬线体还会用在版本号、序号等位置，补齐可打印 ASCII。
    chars.update(chr(c) for c in range(0x20, 0x7F))
    return "".join(sorted(chars))


def main() -> None:
    if not SOURCE.exists():
        sys.exit(f"找不到字体源文件：{SOURCE}")

    text = collect_chars()
    font = TTFont(SOURCE)
    options = subset.Options()
    options.flavor = "woff2"
    options.layout_features = ["*"]
    options.name_IDs = ["*"]
    options.notdef_outline = True
    subsetter = subset.Subsetter(options)
    subsetter.populate(text=text)
    subsetter.subset(font)

    TARGET.parent.mkdir(parents=True, exist_ok=True)
    font.flavor = "woff2"
    font.save(TARGET)

    size_kb = TARGET.stat().st_size / 1024
    print(f"已生成 {TARGET.relative_to(ROOT)}：{len(text)} 个字符，{size_kb:.0f} KB")


if __name__ == "__main__":
    main()
