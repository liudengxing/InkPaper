#!/usr/bin/env python3
"""Unit tests for scripts/release_pipeline.py (offline, stdlib unittest)."""

from __future__ import annotations

import hashlib
import json
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

SCRIPTS_DIR = Path(__file__).resolve().parent.parent
if str(SCRIPTS_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPTS_DIR))

import release_pipeline  # noqa: E402

SAMPLE_PUBSPEC = """name: inkpaper
description: 小纸
version: 1.1.159+10262
"""

SAMPLE_README_ZH = """# InkPaper

## 当前版本

`1.1.158`

说明文字。
"""

SAMPLE_README_EN = """# InkPaper

## Current Version

`1.1.158`

Overview.
"""

SAMPLE_CHANGELOG_ZH = """# 更新日志

---

## [1.1.159] - 2026-12-24

### 新增

- **语音笔记**：支持离线录音。
"""

SAMPLE_CHANGELOG_EN = """# Changelog

---

## [1.1.159] - 2026-12-24

### Added

- **Voice notes**: Record locally.
"""


class ReleasePipelineTests(unittest.TestCase):
    def _seed_repo(self, root: Path) -> None:
        (root / "pubspec.yaml").write_text(SAMPLE_PUBSPEC, encoding="utf-8")
        (root / "README.md").write_text(SAMPLE_README_ZH, encoding="utf-8")
        (root / "README.en.md").write_text(SAMPLE_README_EN, encoding="utf-8")
        (root / "CHANGELOG.md").write_text(SAMPLE_CHANGELOG_ZH, encoding="utf-8")
        (root / "CHANGELOG.en.md").write_text(SAMPLE_CHANGELOG_EN, encoding="utf-8")

    def test_prepare_dry_run_does_not_modify_files(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            self._seed_repo(root)
            changes = release_pipeline.run_prepare(
                root=root,
                version="1.1.160",
                date_text="2026-12-25",
                scaffold=True,
                dry_run=True,
            )
            self.assertEqual(len(changes), 5)
            self.assertEqual((root / "pubspec.yaml").read_text(encoding="utf-8"), SAMPLE_PUBSPEC)
            self.assertEqual((root / "README.md").read_text(encoding="utf-8"), SAMPLE_README_ZH)
            self.assertEqual((root / "README.en.md").read_text(encoding="utf-8"), SAMPLE_README_EN)
            self.assertEqual((root / "CHANGELOG.md").read_text(encoding="utf-8"), SAMPLE_CHANGELOG_ZH)
            self.assertEqual((root / "CHANGELOG.en.md").read_text(encoding="utf-8"), SAMPLE_CHANGELOG_EN)

    def test_prepare_updates_all_files_and_scaffolds(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            self._seed_repo(root)
            release_pipeline.run_prepare(
                root=root,
                version="v1.1.160",
                build_number=10270,
                date_text="2026-12-25",
                scaffold=True,
                dry_run=False,
            )
            self.assertIn("version: 1.1.160+10270", (root / "pubspec.yaml").read_text(encoding="utf-8"))
            self.assertIn("`1.1.160`", (root / "README.md").read_text(encoding="utf-8"))
            self.assertIn("`1.1.160`", (root / "README.en.md").read_text(encoding="utf-8"))
            zh_log = (root / "CHANGELOG.md").read_text(encoding="utf-8")
            en_log = (root / "CHANGELOG.en.md").read_text(encoding="utf-8")
            self.assertIn("## [1.1.160] - 2026-12-25", zh_log)
            self.assertIn("## [1.1.160] - 2026-12-25", en_log)
            self.assertLess(zh_log.index("1.1.160"), zh_log.index("1.1.159"))
            self.assertLess(en_log.index("1.1.160"), en_log.index("1.1.159"))

    def test_prepare_rejects_invalid_version_or_date(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            self._seed_repo(root)
            with self.assertRaises(ValueError):
                release_pipeline.run_prepare(root=root, version="1.2", dry_run=True)
            with self.assertRaises(ValueError):
                release_pipeline.run_prepare(
                    root=root, version="1.1.160", date_text="2026-13-01", dry_run=True
                )

    def test_check_dry_run_skips_verify_and_reports_results(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            self._seed_repo(root)
            with mock.patch.object(release_pipeline, "_run_subprocess", return_value=True) as mocked:
                ok, results = release_pipeline.run_check(
                    root=root, with_fonts=True, dry_run=True
                )
            self.assertTrue(ok)
            called_cmds = [call.args[0] for call in mocked.call_args_list]
            self.assertEqual(called_cmds, [["dart", "tool/inkpaper.dart", "store-check"]])
            status_map = {name: status for name, status, _ in results}
            self.assertEqual(status_map["store-check"], "PASS")
            self.assertEqual(status_map["verify"], "SKIP")
            self.assertEqual(status_map["changelog-lint"], "PASS")
            self.assertEqual(status_map["landing-parse"], "PASS")
            self.assertEqual(status_map["verify-fonts"], "SKIP")

    def test_check_fails_when_store_check_fails(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            self._seed_repo(root)
            with mock.patch.object(release_pipeline, "_run_subprocess", return_value=False):
                ok, results = release_pipeline.run_check(root=root, dry_run=True)
            self.assertFalse(ok)
            status_map = {name: status for name, status, _ in results}
            self.assertEqual(status_map["store-check"], "FAIL")

    def _seed_publish_manifest(self, root: Path, *, version: str = "1.1.159+10262", date: str = "20261224") -> Path:
        pkg_dir = root / "build" / "packages" / version / "20261224T000000Z-release-abcdef12"
        pkg_dir.mkdir(parents=True, exist_ok=True)
        apk_name = f"InkPaper-{version}-release-abcdef12.apk"
        apk_bytes = b"mock-signed-arm64-apk"
        (pkg_dir / apk_name).write_bytes(apk_bytes)
        manifest = {
            "version": version,
            "release_date": date,
            "profile": "release",
            "revision": "abcdef1234567890",
            "dirty": False,
            "analytics": True,
            "artifacts": [
                {
                    "file": apk_name,
                    "bytes": len(apk_bytes),
                    "sha256": hashlib.sha256(apk_bytes).hexdigest(),
                    "abis": ["arm64-v8a"],
                    "target": "android-release",
                }
            ],
        }
        mp = pkg_dir / "manifest.json"
        mp.write_text(json.dumps(manifest), encoding="utf-8")
        return mp

    def test_load_local_release_config_reads_git_ignored_file(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            git_dir = root / ".git"
            git_dir.mkdir()
            (git_dir / "release_local.json").write_text(
                json.dumps(
                    {
                        "quark_drive_cli": "C:/tools/quark-drive.cjs",
                        "quark_target_fid": "target123",
                        "quark_archive_fid": "archive456",
                    }
                ),
                encoding="utf-8",
            )
            with mock.patch.dict("os.environ", {}, clear=True):
                cfg = release_pipeline.load_local_release_config(root)
            self.assertEqual(cfg["quark_drive_cli"], "C:/tools/quark-drive.cjs")
            self.assertEqual(cfg["quark_target_fid"], "target123")
            self.assertEqual(cfg["quark_archive_fid"], "archive456")

    def test_publish_state_machine_failure_and_resume(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            self._seed_repo(root)
            mp = self._seed_publish_manifest(root)
            calls: list[str] = []

            def fail_verify_once(_url: str, _name: str) -> dict[str, object]:
                calls.append("verify_quark")
                return {"ok": False, "error": "simulated network blip"}

            hooks_round1 = {
                "check_github_release": lambda tag, wait: (calls.append("check_github_release"), {"status": "present"})[1],
                "upload_quark": lambda info, cfg: (calls.append("upload_quark"), {"file": info["upload_name"]})[1],
                "verify_quark": fail_verify_once,
                "upload_gitee": lambda tag, info: (calls.append("upload_gitee"), {"ok": True})[1],
                "prune_gitee": lambda keep: (calls.append("prune_gitee"), {"deleted": ["v1.1.153"]})[1],
            }
            ok1, state1 = release_pipeline.run_publish(
                root=root,
                tag="v1.1.159",
                manifest_path=str(mp),
                local_config={"quark_share_url": "https://pan.quark.cn/s/demo"},
                step_hooks=hooks_round1,
            )
            self.assertFalse(ok1)
            self.assertEqual(state1["steps"]["validate_artifact"]["status"], "passed")
            self.assertEqual(state1["steps"]["check_github_release"]["status"], "passed")
            self.assertEqual(state1["steps"]["upload_quark"]["status"], "passed")
            self.assertEqual(state1["steps"]["verify_quark"]["status"], "failed")
            self.assertEqual(state1["steps"]["upload_gitee"]["status"], "pending")

            # Resume: steps 1-3 must be skipped; steps 4-7 complete.
            calls.clear()
            hooks_round2 = {
                "check_github_release": lambda tag, wait: (calls.append("check_github_release"), {"status": "present"})[1],
                "upload_quark": lambda info, cfg: (calls.append("upload_quark"), {"file": info["upload_name"]})[1],
                "verify_quark": lambda url, name: (calls.append("verify_quark"), {"ok": True, "url": url})[1],
                "upload_gitee": lambda tag, info: (calls.append("upload_gitee"), {"ok": True})[1],
                "prune_gitee": lambda keep: (calls.append("prune_gitee"), {"deleted": ["v1.1.153"]})[1],
            }
            ok2, completion = release_pipeline.run_publish(
                root=root,
                tag="v1.1.159",
                manifest_path=str(mp),
                resume=True,
                local_config={"quark_share_url": "https://pan.quark.cn/s/demo"},
                step_hooks=hooks_round2,
            )
            self.assertTrue(ok2)
            self.assertEqual(calls, ["verify_quark", "upload_gitee", "prune_gitee"])
            archive_path = root / "build" / "release-v1.1.159" / "release-completion.json"
            self.assertTrue(archive_path.is_file())
            self.assertEqual(completion["tag"], "v1.1.159")
            self.assertEqual(completion["channels"]["gitee"]["prune"]["deleted"], ["v1.1.153"])


if __name__ == "__main__":
    unittest.main()
