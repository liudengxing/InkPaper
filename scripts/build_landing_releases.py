#!/usr/bin/env python3
"""从仓库的 CHANGELOG.md 与 pubspec.yaml 生成发布页需要的版本数据。

输出 `github pages/assets/releases.js`，页面用它渲染更新日志和版本号；
同时把 index.html 里的静态兜底版本号（无 JS 时的显示、JSON-LD）一起刷新。

用法（在仓库根目录）：

    python scripts/build_landing_releases.py
"""

from __future__ import annotations

import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
CHANGELOG = ROOT / "CHANGELOG.md"
PUBSPEC = ROOT / "pubspec.yaml"
PAGE_DIR = ROOT / "github pages"
DATA_FILE = PAGE_DIR / "assets" / "releases.js"
INDEX = PAGE_DIR / "index.html"

# 页面只展示最近若干个版本，更早的版本指向仓库里的完整更新日志。
MAX_RELEASES = 24

VERSION_HEADING = re.compile(
    r"^## \[(?P<version>\d+\.\d+\.\d+)\](?:\s*-\s*(?P<date>\d{4}-\d{2}-\d{2}))?\s*$"
)
CATEGORY_HEADING = re.compile(r"^###\s+(?P<name>.+?)\s*$")
ITEM = re.compile(r"^[-*]\s+(?P<text>.+?)\s*$")
BOLD_LEAD = re.compile(r"^\*\*(?P<title>.+?)\*\*\s*[：:　]?\s*(?P<text>.*)$")


def read_version() -> tuple[str, str]:
    """返回 (语义版本, 构建号)。"""
    match = re.search(
        r"^version:\s*(\d+\.\d+\.\d+)(?:\+(\d+))?\s*$", PUBSPEC.read_text("utf-8"), re.M
    )
    if not match:
        sys.exit(f"在 {PUBSPEC} 里没找到 version 字段")
    return match.group(1), match.group(2) or ""


def parse_item(line: str) -> dict[str, str]:
    match = BOLD_LEAD.match(line)
    if match:
        return {"title": match.group("title").strip(), "text": match.group("text").strip()}
    return {"title": "", "text": line.strip()}


def parse_changelog() -> list[dict]:
    """按文件顺序（新版本在前）解析出各版本的分类与条目。"""
    releases: list[dict] = []
    current: dict | None = None
    category: dict | None = None

    for raw in CHANGELOG.read_text("utf-8").splitlines():
        line = raw.rstrip()
        heading = VERSION_HEADING.match(line)
        if heading:
            current = {
                "version": heading.group("version"),
                "date": heading.group("date") or "",
                "categories": [],
            }
            category = None
            releases.append(current)
            continue
        if line.startswith("## "):
            # `## [Unreleased]` 之类的非版本标题，结束当前版本。
            current = None
            continue
        if current is None:
            continue

        category_heading = CATEGORY_HEADING.match(line)
        if category_heading:
            category = {"name": category_heading.group("name"), "items": []}
            current["categories"].append(category)
            continue

        stripped = line.strip()
        if not stripped or re.fullmatch(r"[-*_]{3,}", stripped):
            continue

        item = ITEM.match(stripped)
        text = item.group("text") if item else stripped
        if category is None:
            # 版本正文里的散行（内部维护版本的一句话说明）单独归类。
            category = {"name": "说明", "items": []}
            current["categories"].append(category)
        category["items"].append(parse_item(text))

    return [r for r in releases if r["categories"]]


def patch_index(version: str, date: str) -> bool:
    """刷新 index.html 里的静态版本号与发布日期，返回是否有改动。"""
    html = INDEX.read_text("utf-8")
    updated = re.sub(
        r'(<span data-version>)[^<]*(</span>)', rf"\g<1>{version}\g<2>", html
    )
    if date:
        updated = re.sub(
            r'(<span data-date>)[^<]*(</span>)', rf"\g<1>{date}\g<2>", updated
        )
    updated = re.sub(
        r'("softwareVersion":\s*")[^"]*(")', rf"\g<1>{version}\g<2>", updated
    )
    if updated == html:
        return False
    INDEX.write_text(updated, "utf-8")
    return True


def main() -> None:
    version, build = read_version()
    releases = parse_changelog()
    if not releases:
        sys.exit("CHANGELOG.md 里没有解析到任何版本")

    known = {r["version"] for r in releases}
    if version not in known:
        print(f"提示：pubspec 版本 {version} 不在 CHANGELOG 里，页面会显示为当前版本但没有对应日志")

    payload = {
        "version": version,
        "build": build,
        "total": len(releases),
        "releases": releases[:MAX_RELEASES],
    }
    DATA_FILE.parent.mkdir(parents=True, exist_ok=True)
    DATA_FILE.write_text(
        "window.INKPAPER_RELEASES = "
        + json.dumps(payload, ensure_ascii=False, indent=2)
        + ";\n",
        "utf-8",
    )

    patched = patch_index(version, releases[0]["date"])
    print(
        f"已生成 {DATA_FILE.relative_to(ROOT)}：当前版本 {version}，"
        f"收录 {len(releases)} 个版本，展示前 {len(payload['releases'])} 个；"
        f"index.html {'已刷新版本号' if patched else '版本号无需改动'}"
    )


if __name__ == "__main__":
    main()
