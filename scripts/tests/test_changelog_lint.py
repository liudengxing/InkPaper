#!/usr/bin/env python3
"""Unit tests for scripts/changelog_lint.py (offline, stdlib unittest)."""

from __future__ import annotations

import sys
import tempfile
import unittest
from pathlib import Path

SCRIPTS_DIR = Path(__file__).resolve().parent.parent
if str(SCRIPTS_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPTS_DIR))

import changelog_lint  # noqa: E402

VALID_ZH = """# 更新日志

---

## [1.2.0] - 2026-12-25

### 新增

- **离线语音笔记**：首页支持离线录音与转写。

### 优化

- **启动速度**：缩短冷启动等待时间。

### 修复

修复已知问题，提升软件稳定性，优化软件运行效率。
"""

VALID_EN = """# Changelog

---

## [1.2.0] - 2026-12-25

### Added

- **Offline voice notes**: Record and transcribe locally from Home.

### Improved

- **Startup speed**: Reduced cold launch wait time.

### Fixed

Fixed known issues, improved stability and runtime efficiency.
"""


class ChangelogLintTests(unittest.TestCase):
    def _write_pair(self, tmp: Path, zh: str, en: str) -> tuple[Path, Path]:
        zh_path = tmp / "CHANGELOG.md"
        en_path = tmp / "CHANGELOG.en.md"
        zh_path.write_text(zh, encoding="utf-8")
        en_path.write_text(en, encoding="utf-8")
        return zh_path, en_path

    def test_valid_bilingual_entry_passes_strict(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            zh_path, en_path = self._write_pair(Path(td), VALID_ZH, VALID_EN)
            result = changelog_lint.lint_changelogs("1.2.0", zh_path=zh_path, en_path=en_path)
            self.assertEqual(result.errors, [])
            self.assertEqual(result.warnings, [])
            self.assertTrue(result.ok(strict=True))
            self.assertEqual(result.zh_date, "2026-12-25")
            self.assertEqual(result.en_date, "2026-12-25")

    def test_missing_english_section_reports_error(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            zh_path, en_path = self._write_pair(Path(td), VALID_ZH, "# Changelog\n")
            result = changelog_lint.lint_changelogs("1.2.0", zh_path=zh_path, en_path=en_path)
            self.assertFalse(result.ok())
            self.assertTrue(any("CHANGELOG.en.md" in e and "缺少版本段落" in e for e in result.errors))

    def test_invalid_or_mismatched_dates_report_errors(self) -> None:
        bad_en = VALID_EN.replace("2026-12-25", "2026-02-30")
        with tempfile.TemporaryDirectory() as td:
            zh_path, en_path = self._write_pair(Path(td), VALID_ZH, bad_en)
            result = changelog_lint.lint_changelogs("1.2.0", zh_path=zh_path, en_path=en_path)
            self.assertTrue(any("日期非法" in e for e in result.errors))
            self.assertTrue(any("日期不一致" in e for e in result.errors))

    def test_category_order_and_empty_category_errors(self) -> None:
        bad_zh = """# 更新日志

---

## [1.2.0] - 2026-12-25

### 修复

修复已知问题，提升软件稳定性，优化软件运行效率。

### 新增

- **新功能**：补充描述。

### 移除
"""
        with tempfile.TemporaryDirectory() as td:
            zh_path, en_path = self._write_pair(Path(td), bad_zh, VALID_EN)
            result = changelog_lint.lint_changelogs("1.2.0", zh_path=zh_path, en_path=en_path)
            self.assertTrue(any("分类顺序错误" in e for e in result.errors))
            self.assertTrue(any("空分类" in e for e in result.errors))

    def test_tech_term_and_long_entry_warnings(self) -> None:
        warn_zh = """# 更新日志

---

## [1.2.0] - 2026-12-25

### 优化

- **内部重构**：优化了 main.dart 的 SQL 查询逻辑和 CI 构建脚本并补充了大量超出四十个字符长度限制的用户说明文字内容。
"""
        with tempfile.TemporaryDirectory() as td:
            zh_path, en_path = self._write_pair(Path(td), warn_zh, VALID_EN)
            result = changelog_lint.lint_changelogs("1.2.0", zh_path=zh_path, en_path=en_path)
            self.assertEqual(result.errors, [])
            self.assertTrue(result.ok(strict=False))
            self.assertFalse(result.ok(strict=True))
            self.assertTrue(any("超过 40 字" in w for w in result.warnings))
            self.assertTrue(any(".dart" in w for w in result.warnings))
            self.assertTrue(any("SQL" in w for w in result.warnings))
            self.assertTrue(any("CI" in w for w in result.warnings))

    def test_internal_maintenance_release_allowed(self) -> None:
        zh = "# 更新日志\n\n---\n\n## [1.2.0] - 2026-12-25\n\n本次为内部维护更新，使用体验无变化。\n"
        en = "# Changelog\n\n---\n\n## [1.2.0] - 2026-12-25\n\nInternal maintenance release with no change in the user experience.\n"
        with tempfile.TemporaryDirectory() as td:
            zh_path, en_path = self._write_pair(Path(td), zh, en)
            result = changelog_lint.lint_changelogs("1.2.0", zh_path=zh_path, en_path=en_path)
            # build_landing_releases.py maps loose lines into a "说明" category.
            self.assertEqual(result.errors, [])
            self.assertEqual(result.warnings, [])
            self.assertTrue(result.ok(strict=True))


if __name__ == "__main__":
    unittest.main()
