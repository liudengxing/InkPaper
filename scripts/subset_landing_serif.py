#!/usr/bin/env python3
"""给发布页生成标题与演示笔记的思源宋体子集。

分别从 HTML 与 demo.js 收集字形。改动标题或演示文案后重新跑一次：

    python scripts/subset_landing_serif.py
"""

from __future__ import annotations

import re
import shutil
from html import unescape
from pathlib import Path

from fontTools import subset
from fontTools.ttLib import TTFont

ROOT = Path(__file__).resolve().parent.parent
FONTS = ROOT / "fonts" / "sourceHanSerif"
ASSETS = ROOT / "github pages" / "assets"
INDEX = ROOT / "github pages" / "index.html"

# Keep in sync with the --serif selectors in site.css, including the floating card.
SERIF_TAGS = re.compile(
    r'<(h[123]|strong|a(?=\s+class="brand")|div(?=\s+class="float-note"))\b[^>]*>(.*?)</\1>',
    re.S | re.I,
)
TAG = re.compile(r"<[^>]+>")
ASCII = {chr(c) for c in range(0x20, 0x7F)}


def collect_chars(demo: str) -> str:
    chars = ASCII.copy()
    for page in (INDEX, INDEX.with_name("changelog.html")):
        for match in SERIF_TAGS.finditer(page.read_text("utf-8")):
            chars.update(unescape(TAG.sub("", match.group(2))))
            for translation in re.findall(r'data-en="([^"]*)"', match.group()):
                chars.update(unescape(translation))
    # The empty #demo-heading is filled from the feature list after page load.
    features = re.search(r"const\s+features\s*=\s*\[(.*?)\n\];", demo, re.S)
    if not features:
        raise ValueError("找不到演示标题，请检查 demo.js 的 features 定义")
    chars.update(features.group(1))
    return "".join(sorted(chars))


def build_subset(style: str, text: str, target: Path) -> None:
    font = TTFont(FONTS / f"SourceHanSerifCN-{style}.otf", recalcTimestamp=False)
    options = subset.Options()
    options.flavor = "woff2"
    options.layout_features = ["*"]
    options.name_IDs = ["*"]
    options.notdef_outline = True
    subsetter = subset.Subsetter(options)
    subsetter.populate(text=text)
    subsetter.subset(font)

    # Give the modified fonts their own family name and retain the OFL notices.
    family = "InkPaper Web Serif"
    ps_name = f"InkPaperWebSerif-{style}"
    names = {1: family, 3: ps_name, 4: f"{family} {style}", 6: ps_name}
    for record in font["name"].names:
        if record.nameID in names:
            record.string = names[record.nameID].encode(record.getEncoding())
    cff = font["CFF "].cff
    cff.fontNames[0] = ps_name
    top = cff.topDictIndex[0]
    top.FamilyName, top.FullName = family, names[4]
    for i, fd in enumerate(top.FDArray):
        fd.FontName = f"{ps_name}-{i}"
    font.flavor = "woff2"
    font.save(target)

    size_kb = target.stat().st_size / 1024
    print(f"已生成 {target.relative_to(ROOT)}：{len(font.getBestCmap())} 个字符，{size_kb:.0f} KB")


def main() -> None:
    demo = (ASSETS / "demo.js").read_text("utf-8")
    chars = set(demo) | ASCII
    build_subset("Regular", "".join(sorted(chars)), ASSETS / "note.woff2")
    build_subset("Bold", collect_chars(demo), ASSETS / "serif.woff2")
    shutil.copyfile(FONTS / "SourceHanSerif-OFL.txt", ASSETS / "SourceHanSerif-OFL.txt")


if __name__ == "__main__":
    main()
