#!/usr/bin/env python3
"""双语更新日志校验器（CHANGELOG.md / CHANGELOG.en.md）。

校验内容：
1. 目标版本段落同时存在于中英文日志，且标题日期为合法 YYYY-MM-DD 并保持一致；
2. 分类标题在允许集合内、顺序正确、无重复、无空分类；
3. 中文条目符合 CHANGELOG.md 顶部写作规则（功能名粗体开头、全角冒号、句末句号），
   对疑似内部技术词或超长条目给出 warning（--strict 下升级为错误）；
4. 复用 scripts/build_landing_releases.py 解析逻辑，确保发布页可正常解析。

用法：
    python scripts/changelog_lint.py [1.1.159] [--strict] [--json]
"""

from __future__ import annotations

import argparse
import json
import re
import sys
from dataclasses import dataclass, field
from datetime import datetime
from pathlib import Path
from typing import Iterable

ROOT = Path(__file__).resolve().parent.parent
SCRIPTS_DIR = Path(__file__).resolve().parent
if str(SCRIPTS_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPTS_DIR))

import build_landing_releases  # noqa: E402

VERSION_HEADING_RE = re.compile(r"^## \[(\d+\.\d+\.\d+)\](.*)$")
DATED_HEADING_RE = re.compile(
    r"^## \[(?P<version>\d+\.\d+\.\d+)\]\s*-\s*(?P<date>\d{4}-\d{2}-\d{2})\s*$"
)
CATEGORY_RE = re.compile(r"^###\s+(.+?)\s*$")
BULLET_RE = re.compile(r"^-\s+(.+?)\s*$")
ZH_ENTRY_RE = re.compile(r"^\*\*.+?\*\*：.+。$")
EN_ENTRY_RE = re.compile(r"^\*\*.+?\*\*(?::| —) .+[.!?]$")
SEPARATOR_RE = re.compile(r"^[-*_]{3,}$")

ZH_CATEGORY_ORDER = ["新增", "优化", "修复", "移除"]
EN_CATEGORY_ORDER = ["Added", "Changed", "Improved", "Fixed", "Removed"]

ZH_FIX_BOILERPLATE = "修复已知问题，提升软件稳定性，优化软件运行效率。"
ZH_INTERNAL_MAINTENANCE = "本次为内部维护更新，使用体验无变化。"
EN_FIX_BOILERPLATE = "Fixed known issues, improved stability and runtime efficiency."
EN_INTERNAL_MAINTENANCE = "Internal maintenance release with no change in the user experience."

ZH_MAX_LEN = 40
EN_MAX_LEN = 120

# 仅匹配明显属于内部实现的词，不误伤用户可见名词（如 Markdown、WebDAV、Obsidian）。
TECH_TERM_PATTERNS: list[tuple[str, re.Pattern[str]]] = [
    (".dart", re.compile(r"\.dart\b", re.I)),
    (".py", re.compile(r"\.py\b", re.I)),
    (".yaml/.yml", re.compile(r"\.ya?ml\b", re.I)),
    (".gradle", re.compile(r"\.gradle\b", re.I)),
    (".json", re.compile(r"\.json\b", re.I)),
    ("commit", re.compile(r"\bcommit\b", re.I)),
    ("PR", re.compile(r"\bPR\b")),
    ("SQL", re.compile(r"\bSQL\b")),
    ("CI", re.compile(r"\bCI\b")),
    ("API", re.compile(r"\bAPI\b")),
    ("refactor", re.compile(r"\brefactor\b", re.I)),
]


@dataclass
class LintResult:
    version: str
    errors: list[str] = field(default_factory=list)
    warnings: list[str] = field(default_factory=list)
    zh_date: str = ""
    en_date: str = ""

    def ok(self, strict: bool = False) -> bool:
        if self.errors:
            return False
        if strict and self.warnings:
            return False
        return True

    def to_dict(self) -> dict[str, object]:
        return {
            "version": self.version,
            "zh_date": self.zh_date,
            "en_date": self.en_date,
            "errors": self.errors,
            "warnings": self.warnings,
            "ok": len(self.errors) == 0,
        }


def read_pubspec_version(root: Path = ROOT) -> str:
    pubspec = root / "pubspec.yaml"
    if not pubspec.is_file():
        raise ValueError(f"找不到 {pubspec}")
    match = re.search(
        r"^version:\s*(\d+\.\d+\.\d+)(?:\+\d+)?\s*$",
        pubspec.read_text(encoding="utf-8"),
        re.M,
    )
    if not match:
        raise ValueError(f"在 {pubspec} 中未找到合法的 version 字段")
    return match.group(1)


def _is_valid_date(date_text: str) -> bool:
    try:
        datetime.strptime(date_text, "%Y-%m-%d")
        return True
    except ValueError:
        return False


def _extract_version_block(
    content: str, version: str, label: str, result: LintResult
) -> tuple[str, list[str]] | None:
    lines = content.splitlines()
    start_index: int | None = None
    heading_line = ""
    for index, raw in enumerate(lines):
        m = VERSION_HEADING_RE.match(raw.rstrip())
        if m and m.group(1) == version:
            start_index = index
            heading_line = raw.rstrip()
            break

    if start_index is None:
        result.errors.append(f"[{label}] 缺少版本段落 `## [{version}] - YYYY-MM-DD`")
        return None

    dm = DATED_HEADING_RE.match(heading_line)
    if not dm:
        result.errors.append(
            f"[{label}] 版本标题格式不符合 `## [{version}] - YYYY-MM-DD`：{heading_line}"
        )
        date_text = ""
    else:
        date_text = dm.group("date")
        if not _is_valid_date(date_text):
            result.errors.append(f"[{label}] 版本 {version} 的日期非法：{date_text}")

    body: list[str] = []
    for raw in lines[start_index + 1 :]:
        if raw.startswith("## "):
            break
        body.append(raw.rstrip())

    return date_text, body


def _plain_length(text: str) -> int:
    stripped = text.replace("**", "").strip()
    return len(stripped)


def _find_tech_terms(text: str) -> list[str]:
    hits: list[str] = []
    for name, pattern in TECH_TERM_PATTERNS:
        if pattern.search(text):
            hits.append(name)
    return hits


def _lint_categories_and_items(
    body_lines: list[str],
    *,
    label: str,
    version: str,
    lang: str,
    result: LintResult,
) -> None:
    allowed_order = ZH_CATEGORY_ORDER if lang == "zh" else EN_CATEGORY_ORDER
    order_index = {name: idx for idx, name in enumerate(allowed_order)}
    boilerplate = ZH_FIX_BOILERPLATE if lang == "zh" else EN_FIX_BOILERPLATE
    maintenance = ZH_INTERNAL_MAINTENANCE if lang == "zh" else EN_INTERNAL_MAINTENANCE
    max_len = ZH_MAX_LEN if lang == "zh" else EN_MAX_LEN
    entry_re = ZH_ENTRY_RE if lang == "zh" else EN_ENTRY_RE

    categories: list[tuple[str, list[str]]] = []
    current_name: str | None = None
    current_items: list[str] = []
    loose_lines: list[str] = []

    for raw in body_lines:
        stripped = raw.strip()
        if not stripped or SEPARATOR_RE.match(stripped):
            continue
        cm = CATEGORY_RE.match(stripped)
        if cm:
            if current_name is not None:
                categories.append((current_name, current_items))
            current_name = cm.group(1).strip()
            current_items = []
            continue
        if current_name is None:
            loose_lines.append(stripped)
        else:
            current_items.append(stripped)

    if current_name is not None:
        categories.append((current_name, current_items))

    if not categories:
        if len(loose_lines) == 1 and loose_lines[0] == maintenance:
            return
        if not loose_lines:
            result.errors.append(f"[{label}] 版本 {version} 正文为空")
            return
        result.warnings.append(
            f"[{label}] 版本 {version} 未使用标准分类标题（{', '.join(allowed_order)}）"
        )
        return

    seen_categories: set[str] = set()
    last_rank = -1
    for name, items in categories:
        if name not in order_index:
            result.errors.append(
                f"[{label}] 版本 {version} 含非标准分类 `### {name}`"
                f"（允许：{' / '.join(allowed_order)}）"
            )
        else:
            if name in seen_categories:
                result.errors.append(f"[{label}] 版本 {version} 重复分类 `### {name}`")
            rank = order_index[name]
            if rank < last_rank:
                result.errors.append(
                    f"[{label}] 版本 {version} 分类顺序错误：`### {name}`"
                    f"（应按 {' / '.join(allowed_order)} 排列）"
                )
            else:
                last_rank = rank
            seen_categories.add(name)

        if not items:
            result.errors.append(f"[{label}] 版本 {version} 存在空分类 `### {name}`")
            continue

        for line in items:
            if line == boilerplate:
                continue
            bm = BULLET_RE.match(line)
            if not bm:
                result.warnings.append(
                    f"[{label}] 版本 {version} `{name}` 下存在非列表项：{line}"
                )
                continue
            content = bm.group(1).strip()
            if content == boilerplate:
                continue

            if not entry_re.match(content):
                expected = (
                    "`- **功能名**：说明。`（中文全角冒号与句号）"
                    if lang == "zh"
                    else "`- **Feature name**: Description.`"
                )
                result.warnings.append(
                    f"[{label}] 版本 {version} 条目格式建议为 {expected}：{line}"
                )

            plain_len = _plain_length(content)
            if plain_len > max_len:
                result.warnings.append(
                    f"[{label}] 版本 {version} 条目超过 {max_len} 字（当前 {plain_len}）：{content}"
                )

            hits = _find_tech_terms(content)
            if hits:
                result.warnings.append(
                    f"[{label}] 版本 {version} 条目疑似含技术词（{', '.join(hits)}）：{content}"
                )


def _check_landing_parser(path: Path, version: str, label: str, result: LintResult) -> None:
    releases = build_landing_releases.parse_changelog(path)
    matched = next((r for r in releases if r["version"] == version), None)
    if matched is None:
        result.errors.append(
            f"[{label}] build_landing_releases.py 未能解析到版本 {version}（或无有效分类内容）"
        )
        return
    if not matched.get("categories"):
        result.errors.append(
            f"[{label}] build_landing_releases.py 解析到的版本 {version} 分类为空"
        )


def lint_changelogs(
    version: str,
    *,
    zh_path: Path,
    en_path: Path,
) -> LintResult:
    result = LintResult(version=version)

    if not re.fullmatch(r"\d+\.\d+\.\d+", version):
        result.errors.append(f"版本号格式非法：{version}（应为 X.Y.Z）")
        return result

    if not zh_path.is_file():
        result.errors.append(f"缺少文件：{zh_path}")
        return result
    if not en_path.is_file():
        result.errors.append(f"缺少文件：{en_path}")
        return result

    zh_content = zh_path.read_text(encoding="utf-8")
    en_content = en_path.read_text(encoding="utf-8")

    zh_block = _extract_version_block(zh_content, version, zh_path.name, result)
    en_block = _extract_version_block(en_content, version, en_path.name, result)

    if zh_block is not None:
        result.zh_date, zh_body = zh_block
        _lint_categories_and_items(
            zh_body, label=zh_path.name, version=version, lang="zh", result=result
        )
        _check_landing_parser(zh_path, version, zh_path.name, result)

    if en_block is not None:
        result.en_date, en_body = en_block
        _lint_categories_and_items(
            en_body, label=en_path.name, version=version, lang="en", result=result
        )
        _check_landing_parser(en_path, version, en_path.name, result)

    if result.zh_date and result.en_date and result.zh_date != result.en_date:
        result.errors.append(
            f"中英文日志日期不一致：{zh_path.name} 为 {result.zh_date}，"
            f"{en_path.name} 为 {result.en_date}"
        )

    return result


def main(argv: Iterable[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="校验双语更新日志 CHANGELOG.md 与 CHANGELOG.en.md")
    parser.add_argument("version", nargs="?", help="目标版本号（如 1.1.159），省略则读 pubspec.yaml")
    parser.add_argument("--root", type=Path, default=ROOT, help="仓库根目录")
    parser.add_argument("--zh", type=Path, default=None, help="中文日志路径")
    parser.add_argument("--en", type=Path, default=None, help="英文日志路径")
    parser.add_argument("--strict", action="store_true", help="将 warning 也视为失败")
    parser.add_argument("--json", action="store_true", dest="as_json", help="输出 JSON 格式")
    args = parser.parse_args(list(argv) if argv is not None else None)

    try:
        version = args.version.lstrip("v") if args.version else read_pubspec_version(args.root)
    except ValueError as error:
        print(f"错误：{error}", file=sys.stderr)
        return 1

    zh_path = args.zh or (args.root / "CHANGELOG.md")
    en_path = args.en or (args.root / "CHANGELOG.en.md")
    result = lint_changelogs(version, zh_path=zh_path, en_path=en_path)

    if args.as_json:
        print(json.dumps(result.to_dict(), ensure_ascii=False, indent=2))
    else:
        for err in result.errors:
            print(f"[ERROR] {err}")
        for warn in result.warnings:
            print(f"[WARN]  {warn}")
        status = "PASS" if result.ok(strict=args.strict) else "FAIL"
        print(
            f"changelog-lint {version}: {status} "
            f"({len(result.errors)} error(s), {len(result.warnings)} warning(s))"
        )

    return 0 if result.ok(strict=args.strict) else 1


if __name__ == "__main__":
    raise SystemExit(main())
