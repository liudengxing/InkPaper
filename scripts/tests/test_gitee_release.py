#!/usr/bin/env python3
"""Unit tests for Phase 2 additions in scripts/gitee_release.py (offline)."""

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

import gitee_release  # noqa: E402


class GiteeReleasePhase2Tests(unittest.TestCase):
    def _create_manifest(self, root: Path, *, dirty: bool = False, sha_override: str | None = None) -> Path:
        apk_bytes = b"fake-apk-content-for-unit-test"
        apk_name = "InkPaper-1.1.160+10263-release-abcdef12.apk"
        apk_path = root / apk_name
        apk_path.write_bytes(apk_bytes)
        sha = sha_override if sha_override is not None else hashlib.sha256(apk_bytes).hexdigest()
        manifest = {
            "version": "1.1.160+10263",
            "release_date": "20261225",
            "profile": "release",
            "revision": "abcdef1234567890",
            "dirty": dirty,
            "analytics": True,
            "artifacts": [
                {
                    "file": apk_name,
                    "bytes": len(apk_bytes),
                    "sha256": sha,
                    "abis": ["arm64-v8a"],
                    "target": "android-release",
                }
            ],
        }
        mp = root / "manifest.json"
        mp.write_text(json.dumps(manifest), encoding="utf-8")
        return mp

    def test_load_manifest_apk_clean_succeeds(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            mp = self._create_manifest(Path(td), dirty=False)
            info = gitee_release.load_manifest_apk(mp, expected_tag="v1.1.160")
            self.assertEqual(info["tag"], "v1.1.160")
            self.assertEqual(info["upload_name"], "InkPaper-v1.1.160-android.apk")
            self.assertEqual(info["abis"], ["arm64-v8a"])

    def test_load_manifest_apk_rejects_dirty_and_bad_sha(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            dirty_mp = self._create_manifest(Path(td), dirty=True)
            with self.assertRaises(ValueError):
                gitee_release.load_manifest_apk(dirty_mp, expected_tag="v1.1.160")
            bad_sha_mp = self._create_manifest(Path(td), dirty=False, sha_override="0" * 64)
            with self.assertRaises(ValueError):
                gitee_release.load_manifest_apk(bad_sha_mp, expected_tag="v1.1.160")

    def test_select_releases_to_prune_keeps_latest_five_semver(self) -> None:
        releases = [
            {"id": i, "tag_name": f"v1.1.{v}"}
            for i, v in enumerate([154, 159, 155, 160, 156, 158, 157, 153], start=1)
        ]
        releases.append({"id": 99, "tag_name": "notes-only"})
        to_prune = gitee_release.select_releases_to_prune(releases, 5)
        self.assertEqual([r["tag_name"] for r in to_prune], ["v1.1.155", "v1.1.154", "v1.1.153"])

    def test_prune_dry_run_never_calls_delete(self) -> None:
        releases = [{"id": i, "tag_name": f"v1.1.{150 + i}"} for i in range(7)]
        with mock.patch.object(gitee_release, "list_gitee_releases", return_value=releases), \
             mock.patch.object(gitee_release, "gitee_api") as mocked_api:
            report = gitee_release.prune_gitee_releases("tok", "o", "r", 5, dry_run=True)
        self.assertEqual(report["planned"], ["v1.1.151", "v1.1.150"])
        self.assertEqual(report["deleted"], [])
        mocked_api.assert_not_called()

    def test_verify_anonymous_download_retries_then_succeeds(self) -> None:
        payload = b"hello-inkpaper"
        sha = hashlib.sha256(payload).hexdigest()
        side_effects = [(502, b"bad gateway"), (200, payload)]
        with mock.patch.object(gitee_release, "_request", side_effect=side_effects), \
             mock.patch.object(gitee_release.time, "sleep"):
            result = gitee_release.verify_anonymous_download(
                "https://example.invalid/app.apk", len(payload), sha, retries=2
            )
        self.assertTrue(result["ok"])
        self.assertEqual(result["attempts"], 2)
        self.assertEqual(result["bytes"], len(payload))
        self.assertEqual(result["sha256"], sha)


if __name__ == "__main__":
    unittest.main()
