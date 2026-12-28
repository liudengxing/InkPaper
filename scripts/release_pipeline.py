#!/usr/bin/env python3
"""InkPaper 发版流水线编排脚本（Phase 1 & 2：prepare / check / publish）。

仅依赖 Python 3 标准库。

子命令：
  prepare <version> [--build-number N] [--date YYYY-MM-DD] [--scaffold] [--dry-run]
      联动更新 pubspec.yaml、README.md、README.en.md；可选生成双语 CHANGELOG 空模板段。
  check [--version X.Y.Z] [--with-fonts] [--strict-changelog] [--dry-run]
      串联 store-check、verify、双语日志 lint、build_landing_releases.py 解析校验，
      可选追加 scripts/verify_fonts.py --source both。
      --dry-run 下只执行轻量只读门禁并跳过耗时的 dart tool/inkpaper.dart verify。
  publish <vX.Y.Z> [--manifest PATH] [--channels quark,gitee] [--keep-gitee 5]
      [--resume] [--skip-prune] [--wait-github] [--dry-run]
      维护 build/release-<ver>/release-state.json 7 步状态机并输出 release-completion.json。
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import subprocess
import sys
import urllib.error
import urllib.request
from datetime import datetime, timedelta, timezone
from pathlib import Path
from typing import Iterable

ROOT = Path(__file__).resolve().parent.parent
SCRIPTS_DIR = Path(__file__).resolve().parent
if str(SCRIPTS_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPTS_DIR))

import build_landing_releases  # noqa: E402
import changelog_lint  # noqa: E402
import gitee_release  # noqa: E402
import release_notes  # noqa: E402

PUBSPEC_VERSION_RE = re.compile(r"^(version:\s*)(\d+\.\d+\.\d+)\+(\d+)(\s*)$", re.M)
CHINA_TZ = timezone(timedelta(hours=8))

README_SECTIONS = {
    "README.md": "## 当前版本",
    "README.en.md": "## Current Version",
}


def today_china() -> str:
    return datetime.now(CHINA_TZ).strftime("%Y-%m-%d")


def validate_date(date_text: str) -> str:
    try:
        datetime.strptime(date_text, "%Y-%m-%d")
    except ValueError as exc:
        raise ValueError(f"日期格式非法：{date_text}（应为 YYYY-MM-DD）") from exc
    return date_text


def read_pubspec_full_version(root: Path = ROOT) -> tuple[str, int]:
    pubspec = root / "pubspec.yaml"
    if not pubspec.is_file():
        raise ValueError(f"找不到 {pubspec}")
    match = PUBSPEC_VERSION_RE.search(pubspec.read_text(encoding="utf-8"))
    if not match:
        raise ValueError(f"在 {pubspec} 中未找到 `version: X.Y.Z+N`")
    return match.group(2), int(match.group(3))


def update_pubspec_text(content: str, version: str, build_number: int) -> tuple[str, str]:
    match = PUBSPEC_VERSION_RE.search(content)
    if not match:
        raise ValueError("pubspec.yaml 中未找到 `version: X.Y.Z+N`")
    old_full = f"{match.group(2)}+{match.group(3)}"
    new_full = f"{version}+{build_number}"
    updated = (
        content[: match.start()]
        + f"{match.group(1)}{new_full}{match.group(4)}"
        + content[match.end() :]
    )
    return updated, f"{old_full} -> {new_full}"


def update_readme_text(
    content: str, section_heading: str, target_version: str, filename: str
) -> tuple[str, str]:
    newline = "\r\n" if "\r\n" in content else "\n"
    lines = content.splitlines(keepends=True)
    start = next(
        (i for i, line in enumerate(lines) if line.strip() == section_heading),
        -1,
    )
    if start < 0:
        raise ValueError(f"{filename} 缺少段落 `{section_heading}`")

    for i in range(start + 1, len(lines)):
        stripped = lines[i].strip()
        if stripped.startswith("## "):
            break
        match = re.search(r"`([^`]+)`", lines[i])
        if match:
            old_ver = match.group(1).strip()
            line_ending = "\r\n" if lines[i].endswith("\r\n") else ("\n" if lines[i].endswith("\n") else "")
            body = lines[i][: len(lines[i]) - len(line_ending)]
            new_body = body[: match.start(1)] + target_version + body[match.end(1) :]
            lines[i] = new_body + line_ending
            return "".join(lines), f"{old_ver} -> {target_version}"

    raise ValueError(f"{filename} 的 `{section_heading}` 段落中未找到反引号版本号")


def scaffold_changelog_text(
    content: str, version: str, date_text: str, lang: str
) -> tuple[str, str | None]:
    if re.search(rf"^## \[{re.escape(version)}\]", content, re.M):
        return content, None

    newline = "\r\n" if "\r\n" in content else "\n"
    if lang == "zh":
        block = newline.join(
            [
                f"## [{version}] - {date_text}",
                "",
                "### 新增",
                "",
                "### 优化",
                "",
                "### 修复",
                "",
                changelog_lint.ZH_FIX_BOILERPLATE,
                "",
                "---",
                "",
            ]
        )
    else:
        block = newline.join(
            [
                f"## [{version}] - {date_text}",
                "",
                "### Added",
                "",
                "### Improved",
                "",
                "### Fixed",
                "",
                changelog_lint.EN_FIX_BOILERPLATE,
                "",
                "---",
                "",
            ]
        )

    sep_match = re.search(r"^---\s*\r?\n", content, re.M)
    if sep_match:
        insert_pos = sep_match.end()
        prefix = content[:insert_pos]
        suffix = content[insert_pos:]
        if not suffix.startswith(("\n", "\r")):
            return prefix + newline + block + suffix, f"插入空模板 `## [{version}] - {date_text}`"
        stripped_suffix = suffix.lstrip("\r\n")
        return prefix + newline + block + newline + stripped_suffix, (
            f"插入空模板 `## [{version}] - {date_text}`"
        )

    first_heading = re.search(r"^## \[\d+\.\d+\.\d+\]", content, re.M)
    if first_heading:
        insert_pos = first_heading.start()
        return (
            content[:insert_pos] + block + newline + content[insert_pos:],
            f"插入空模板 `## [{version}] - {date_text}`",
        )

    sep = "" if content.endswith(("\n", "\r")) else newline
    return content + sep + newline + block, f"追加空模板 `## [{version}] - {date_text}`"


def run_prepare(
    *,
    root: Path,
    version: str,
    build_number: int | None = None,
    date_text: str | None = None,
    scaffold: bool = False,
    dry_run: bool = False,
) -> list[tuple[str, str]]:
    clean_version = version.lstrip("v").strip()
    if not re.fullmatch(r"\d+\.\d+\.\d+", clean_version):
        raise ValueError(f"目标版本号非法：{version}（应为 X.Y.Z）")

    _, cur_build = read_pubspec_full_version(root)
    target_build = cur_build + 1 if build_number is None else build_number
    if target_build <= 0:
        raise ValueError(f"构建号必须为正整数，收到：{target_build}")

    target_date = validate_date(date_text or today_china())
    pending_writes: list[tuple[Path, str, str]] = []
    changes: list[tuple[str, str]] = []

    pubspec_path = root / "pubspec.yaml"
    pubspec_old = pubspec_path.read_text(encoding="utf-8")
    pubspec_new, pubspec_summary = update_pubspec_text(pubspec_old, clean_version, target_build)
    pending_writes.append((pubspec_path, pubspec_new, pubspec_summary))
    changes.append(("pubspec.yaml", pubspec_summary))

    for filename, heading in README_SECTIONS.items():
        path = root / filename
        if not path.is_file():
            raise ValueError(f"缺少文件：{path}")
        old_text = path.read_text(encoding="utf-8")
        new_text, summary = update_readme_text(old_text, heading, clean_version, filename)
        pending_writes.append((path, new_text, summary))
        changes.append((filename, summary))

    if scaffold:
        for filename, lang in (("CHANGELOG.md", "zh"), ("CHANGELOG.en.md", "en")):
            path = root / filename
            if not path.is_file():
                raise ValueError(f"缺少文件：{path}")
            old_text = path.read_text(encoding="utf-8")
            new_text, summary = scaffold_changelog_text(old_text, clean_version, target_date, lang)
            if summary is not None:
                pending_writes.append((path, new_text, summary))
                changes.append((filename, summary))
            else:
                changes.append((filename, f"已存在 `## [{clean_version}]`，跳过"))

    if not dry_run:
        for path, content, _ in pending_writes:
            path.write_text(content, encoding="utf-8")

    return changes


def _check_landing_parse(root: Path, version: str) -> tuple[bool, str]:
    zh_path = root / "CHANGELOG.md"
    en_path = root / "CHANGELOG.en.md"
    try:
        zh_releases = build_landing_releases.parse_changelog(zh_path)
        en_releases = build_landing_releases.parse_changelog(en_path)
    except (OSError, ValueError) as exc:
        return False, f"解析失败：{exc}"

    zh_ok = any(r["version"] == version and r.get("categories") for r in zh_releases)
    en_ok = any(r["version"] == version and r.get("categories") for r in en_releases)
    if not zh_ok or not en_ok:
        missing = []
        if not zh_ok:
            missing.append("CHANGELOG.md")
        if not en_ok:
            missing.append("CHANGELOG.en.md")
        return False, f"发布页解析器未解析到 {version}（{', '.join(missing)}）"
    return True, f"发布页解析通过（zh={len(zh_releases)} 版, en={len(en_releases)} 版）"


def _run_subprocess(cmd: list[str], cwd: Path) -> bool:
    print(f"\n> {' '.join(cmd)}", flush=True)
    proc = subprocess.run(cmd, cwd=cwd, shell=(sys.platform == "win32"))
    return proc.returncode == 0


def run_check(
    *,
    root: Path,
    version: str | None = None,
    with_fonts: bool = False,
    strict_changelog: bool = False,
    dry_run: bool = False,
) -> tuple[bool, list[tuple[str, str, str]]]:
    target_version = version.lstrip("v") if version else read_pubspec_full_version(root)[0]
    results: list[tuple[str, str, str]] = []

    print(f"release-check 目标版本：{target_version}（dry_run={dry_run}）", flush=True)

    # 1. store-check
    store_ok = _run_subprocess(["dart", "tool/inkpaper.dart", "store-check"], root)
    results.append(("store-check", "PASS" if store_ok else "FAIL", "dart tool/inkpaper.dart store-check"))

    # 2. verify（--dry-run 下跳过耗时全量测试）
    if dry_run:
        print("\n[SKIP] dart tool/inkpaper.dart verify（--dry-run 模式跳过全量测试）", flush=True)
        results.append(("verify", "SKIP", "--dry-run 跳过"))
    else:
        verify_ok = _run_subprocess(["dart", "tool/inkpaper.dart", "verify"], root)
        results.append(("verify", "PASS" if verify_ok else "FAIL", "dart tool/inkpaper.dart verify"))

    # 3. 双语 CHANGELOG lint
    print(f"\n> changelog_lint {target_version}", flush=True)
    lint_result = changelog_lint.lint_changelogs(
        target_version,
        zh_path=root / "CHANGELOG.md",
        en_path=root / "CHANGELOG.en.md",
    )
    for err in lint_result.errors:
        print(f"  [ERROR] {err}")
    for warn in lint_result.warnings:
        print(f"  [WARN]  {warn}")
    lint_ok = lint_result.ok(strict=strict_changelog)
    results.append(
        (
            "changelog-lint",
            "PASS" if lint_ok else "FAIL",
            f"{len(lint_result.errors)} error(s), {len(lint_result.warnings)} warning(s)",
        )
    )

    # 4. build_landing_releases.py 解析校验（只读，不写盘）
    print(f"\n> build_landing_releases parse check ({target_version})", flush=True)
    landing_ok, landing_detail = _check_landing_parse(root, target_version)
    print(f"  [{'OK' if landing_ok else 'FAIL'}] {landing_detail}")
    results.append(("landing-parse", "PASS" if landing_ok else "FAIL", landing_detail))

    # 5. 可选双源字体校验
    if with_fonts:
        if dry_run:
            print("\n[SKIP] verify_fonts.py --source both（--dry-run 模式跳过）", flush=True)
            results.append(("verify-fonts", "SKIP", "--dry-run 跳过"))
        else:
            fonts_ok = _run_subprocess(
                [sys.executable, "scripts/verify_fonts.py", "--source", "both"], root
            )
            results.append(
                ("verify-fonts", "PASS" if fonts_ok else "FAIL", "verify_fonts.py --source both")
            )

    print("\n=== release-check 汇总 ===")
    for name, status, detail in results:
        print(f"  [{status:4s}] {name:15s} {detail}")

    overall_ok = all(status != "FAIL" for _, status, _ in results)
    return overall_ok, results


def now_iso_china() -> str:
    return datetime.now(CHINA_TZ).isoformat(timespec="seconds")


def load_local_release_config(root: Path = ROOT) -> dict[str, str]:
    """从本地忽略文件 `.git/release_local.json` 读取非凭据配置（如夸克目录 fid）。"""
    config: dict[str, str] = {}
    cfg_path = root / ".git" / "release_local.json"
    if cfg_path.is_file():
        raw = json.loads(cfg_path.read_text(encoding="utf-8"))
        if isinstance(raw, dict):
            for key in ("quark_drive_cli", "quark_target_fid", "quark_archive_fid", "quark_share_url"):
                val = raw.get(key)
                if isinstance(val, str) and val.strip():
                    config[key] = val.strip()

    # 环境变量仅作临时覆盖
    env_map = {
        "QUARK_DRIVE_CLI": "quark_drive_cli",
        "QUARK_TARGET_FID": "quark_target_fid",
        "QUARK_ARCHIVE_FID": "quark_archive_fid",
        "QUARK_SHARE_URL": "quark_share_url",
    }
    for env_key, cfg_key in env_map.items():
        val = os.environ.get(env_key, "").strip()
        if val:
            config[cfg_key] = val
    config.setdefault("quark_share_url", release_notes.QUARK_SHARE)
    return config


def _find_latest_clean_manifest(root: Path, sem_version: str) -> Path:
    packages_dir = root / "build" / "packages"
    if not packages_dir.is_dir():
        raise ValueError(f"未找到本地构建目录：{packages_dir}")

    candidates: list[Path] = []
    for version_dir in sorted(packages_dir.iterdir(), reverse=True):
        if not version_dir.is_dir():
            continue
        if version_dir.name != sem_version and not version_dir.name.startswith(f"{sem_version}+"):
            continue
        for manifest in sorted(version_dir.rglob("manifest.json"), reverse=True):
            try:
                data = json.loads(manifest.read_text(encoding="utf-8"))
            except (OSError, json.JSONDecodeError):
                continue
            if data.get("dirty") is False:
                candidates.append(manifest)
    if not candidates:
        raise ValueError(
            f"在 {packages_dir} 中未找到版本 {sem_version} 的 clean manifest.json（dirty == false）"
        )
    return candidates[0]


def _sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def _validate_manifest_for_publish(root: Path, tag: str, manifest_path: Path) -> dict[str, object]:
    info = gitee_release.load_manifest_apk(str(manifest_path), expected_tag=tag)
    sem_version = tag.lstrip("v")
    changelog_path = root / "CHANGELOG.md"
    if changelog_path.is_file():
        zh_text = changelog_path.read_text(encoding="utf-8")
        heading = re.search(
            rf"^## \[{re.escape(sem_version)}\]\s*-\s*(\d{{4}}-\d{{2}}-\d{{2}})\s*$",
            zh_text,
            re.M,
        )
        if not heading:
            raise ValueError(f"CHANGELOG.md 缺少带日期的版本标题：## [{sem_version}] - YYYY-MM-DD")
        recorded_date = heading.group(1).replace("-", "")
        if info["release_date"] and info["release_date"] != recorded_date:
            raise ValueError(
                f"manifest release_date ({info['release_date']}) 与 CHANGELOG.md 日期 ({recorded_date}) 不一致；"
                "请重打正式包并显式传入 --release-date YYYYMMDD"
            )
    manifest_raw = json.loads(manifest_path.read_text(encoding="utf-8"))
    aab_entry = None
    for artifact in manifest_raw.get("artifacts") or []:
        if str(artifact.get("file", "")).endswith(".aab"):
            aab_path = manifest_path.parent / artifact["file"]
            aab_entry = {
                "path": str(aab_path),
                "bytes": artifact.get("bytes"),
                "sha256": artifact.get("sha256"),
                "abis": list(artifact.get("abis") or []),
            }
            break
    info["local_aab"] = aab_entry
    return info


def _check_quark_public_share(share_url: str, filename: str, *, timeout: int = 20) -> dict[str, object]:
    """只读请求检查夸克公开分享页是否包含目标文件名；遇风控/无返回时由调用方降级人工确认。"""
    req = urllib.request.Request(share_url, headers={"User-Agent": "curl/8.9.1"})
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            body = resp.read().decode("utf-8", errors="replace")
            if filename in body:
                return {"ok": True, "url": share_url, "mode": "readonly-http", "matched": filename}
            return {
                "ok": False,
                "url": share_url,
                "mode": "readonly-http",
                "error": "公开页面 HTML 未直接包含文件名（可能为前端动态渲染或尚未生效）",
            }
    except (urllib.error.URLError, OSError, ValueError) as exc:
        return {"ok": False, "url": share_url, "mode": "readonly-http", "error": str(exc)}


def _prompt_manual_confirm(message: str, *, auto_yes: bool = False) -> bool:
    print(f"\n[人工确认] {message}", flush=True)
    if auto_yes:
        print("  -> 已传入 --yes，跳过交互并视为已确认。")
        return True
    try:
        answer = input("  已完成上述操作？输入 y 继续，其它键中止 [y/N]: ").strip().lower()
    except EOFError:
        return False
    return answer in ("y", "yes")


PUBLISH_STEPS = [
    "validate_artifact",
    "check_github_release",
    "upload_quark",
    "verify_quark",
    "upload_gitee",
    "prune_gitee",
    "write_archive",
]


def _load_or_init_state(
    state_path: Path, *, tag: str, manifest_info: dict[str, object], resume: bool
) -> dict[str, object]:
    if resume and state_path.is_file():
        state = json.loads(state_path.read_text(encoding="utf-8"))
        if state.get("tag") != tag:
            raise ValueError(f"状态文件 tag ({state.get('tag')}) 与目标 tag ({tag}) 不一致")
        return state
    return {
        "version": manifest_info["version"],
        "tag": tag,
        "commit": manifest_info["revision"],
        "release_date": manifest_info["release_date"],
        "manifest_path": manifest_info["manifest_path"],
        "updated_at": now_iso_china(),
        "steps": {step: {"status": "pending"} for step in PUBLISH_STEPS},
    }


def _save_state(state_path: Path, state: dict[str, object]) -> None:
    state["updated_at"] = now_iso_china()
    state_path.parent.mkdir(parents=True, exist_ok=True)
    state_path.write_text(json.dumps(state, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")


def _mark_step(
    state_path: Path,
    state: dict[str, object],
    step: str,
    status: str,
    *,
    details: dict[str, object] | None = None,
    error: str | None = None,
) -> None:
    entry: dict[str, object] = {"status": status, "at": now_iso_china()}
    if details is not None:
        entry["details"] = details
    if error is not None:
        entry["error"] = error
    state.setdefault("steps", {})[step] = entry
    _save_state(state_path, state)


def run_publish(
    *,
    root: Path,
    tag: str,
    manifest_path: str | None = None,
    channels: list[str] | None = None,
    keep_gitee: int = 5,
    skip_prune: bool = False,
    wait_github: bool = False,
    resume: bool = False,
    dry_run: bool = False,
    auto_yes: bool = False,
    local_config: dict[str, str] | None = None,
    step_hooks: dict[str, object] | None = None,
) -> tuple[bool, dict[str, object]]:
    """执行 7 步发布状态机，支持 --resume 断点续跑与 --dry-run 预演。

    step_hooks 仅供离线单元测试注入 mock，不用于生产路径。
    """
    clean_tag = tag if tag.startswith("v") else f"v{tag}"
    if not re.fullmatch(r"v\d+\.\d+\.\d+", clean_tag):
        raise ValueError(f"目标 tag 非法：{tag}（应为 vX.Y.Z）")
    sem_version = clean_tag[1:]
    enabled_channels = set(channels or ["quark", "gitee"])
    cfg = local_config if local_config is not None else load_local_release_config(root)
    hooks = step_hooks or {}

    resolved_manifest = (
        Path(manifest_path) if manifest_path else _find_latest_clean_manifest(root, sem_version)
    )
    release_dir = root / "build" / f"release-{clean_tag}"
    state_path = release_dir / "release-state.json"
    archive_path = release_dir / "release-completion.json"

    # Step 1 前先读取基础 manifest 以便初始化 state
    manifest_info = _validate_manifest_for_publish(root, clean_tag, resolved_manifest)
    state = _load_or_init_state(state_path, tag=clean_tag, manifest_info=manifest_info, resume=resume)

    def is_done(step: str) -> bool:
        return resume and state.get("steps", {}).get(step, {}).get("status") == "passed"

    print(
        f"release-publish {clean_tag} | channels={sorted(enabled_channels)} "
        f"| keep_gitee={keep_gitee} | resume={resume} | dry_run={dry_run}",
        flush=True,
    )

    # 1. validate_artifact
    if is_done("validate_artifact"):
        print("  [SKIP] validate_artifact（已 passed）")
    else:
        print(f"  [RUN ] validate_artifact: {resolved_manifest}")
        _mark_step(
            state_path,
            state,
            "validate_artifact",
            "passed",
            details={
                "manifest_path": str(resolved_manifest),
                "version": manifest_info["version"],
                "bytes": manifest_info["bytes"],
                "sha256": manifest_info["sha256"],
                "abis": manifest_info["abis"],
            },
        )

    # 2. check_github_release
    if is_done("check_github_release"):
        print("  [SKIP] check_github_release（已 passed）")
    else:
        print("  [RUN ] check_github_release")
        if dry_run:
            _mark_step(
                state_path,
                state,
                "check_github_release",
                "passed",
                details={"status": "dry-run", "url": f"{release_notes.GITHUB_REPO}/releases/tag/{clean_tag}"},
            )
        elif "check_github_release" in hooks:
            gh_detail = hooks["check_github_release"](clean_tag, wait_github)
            _mark_step(state_path, state, "check_github_release", "passed", details=gh_detail)
        else:
            try:
                token = gitee_release._git_credential_token("liudengxing/InkPaper")
                gh = gitee_release.github_release(clean_tag, "liudengxing/InkPaper", token, allow_missing=True)
                if gh:
                    gh_detail = {
                        "status": "present",
                        "url": gh.get("html_url", ""),
                        "assets": [a.get("name") for a in (gh.get("assets") or [])],
                    }
                else:
                    gh_detail = {"status": "pending", "url": f"{release_notes.GITHUB_REPO}/releases/tag/{clean_tag}"}
                _mark_step(state_path, state, "check_github_release", "passed", details=gh_detail)
            except Exception as exc:  # noqa: BLE001
                _mark_step(
                    state_path,
                    state,
                    "check_github_release",
                    "passed",
                    details={"status": "unreachable", "warning": str(exc)},
                )

    # 3. upload_quark
    if "quark" not in enabled_channels:
        print("  [SKIP] upload_quark（渠道未启用）")
    elif is_done("upload_quark"):
        print("  [SKIP] upload_quark（已 passed）")
    else:
        print("  [RUN ] upload_quark")
        if dry_run:
            print(f"    [DRY-RUN] 将上传 {manifest_info['upload_name']} 到夸克目录 fid={cfg.get('quark_target_fid', '(未配置)')}")
            _mark_step(
                state_path,
                state,
                "upload_quark",
                "passed",
                details={
                    "dry_run": True,
                    "file": manifest_info["upload_name"],
                    "target_fid": cfg.get("quark_target_fid", ""),
                    "archive_fid": cfg.get("quark_archive_fid", ""),
                    "config_source": ".git/release_local.json",
                },
            )
        elif "upload_quark" in hooks:
            try:
                qk_detail = hooks["upload_quark"](manifest_info, cfg)
                _mark_step(state_path, state, "upload_quark", "passed", details=qk_detail)
            except Exception as exc:  # noqa: BLE001
                _mark_step(state_path, state, "upload_quark", "failed", error=str(exc))
                return False, state
        else:
            cli = cfg.get("quark_drive_cli", "")
            target_fid = cfg.get("quark_target_fid", "")
            if cli and target_fid and Path(cli).is_file():
                cmd = ["node", cli, "upload", str(manifest_info["apk_path"]), "--parent-fid", target_fid]
                proc = subprocess.run(cmd, cwd=root)
                if proc.returncode == 0:
                    _mark_step(
                        state_path,
                        state,
                        "upload_quark",
                        "passed",
                        details={
                            "file": manifest_info["upload_name"],
                            "target_fid": target_fid,
                            "archive_fid": cfg.get("quark_archive_fid", ""),
                            "mode": "cli",
                        },
                    )
                else:
                    msg = (
                        f"quark-drive.cjs 返回退出码 {proc.returncode}。请手动将 "
                        f"{manifest_info['apk_path']}（SHA256: {manifest_info['sha256']}）上传至夸克并归档上一版。"
                    )
                    if _prompt_manual_confirm(msg, auto_yes=auto_yes):
                        _mark_step(
                            state_path,
                            state,
                            "upload_quark",
                            "passed",
                            details={"mode": "manual-confirmed", "file": manifest_info["upload_name"]},
                        )
                    else:
                        _mark_step(state_path, state, "upload_quark", "failed", error=f"exit {proc.returncode}")
                        return False, state
            else:
                msg = (
                    "未在 .git/release_local.json 配置可用的 quark_drive_cli / quark_target_fid。\n"
                    f"  请手动上传 {manifest_info['apk_path']}（重命名：{manifest_info['upload_name']}，"
                    f"SHA256: {manifest_info['sha256']}）至夸克「软件分享 / inkPaper 笔记」，并把上一版移入「历史版本」。"
                )
                if _prompt_manual_confirm(msg, auto_yes=auto_yes):
                    _mark_step(
                        state_path,
                        state,
                        "upload_quark",
                        "passed",
                        details={"mode": "manual-confirmed", "file": manifest_info["upload_name"]},
                    )
                else:
                    _mark_step(state_path, state, "upload_quark", "failed", error="未配置夸克本地参数且未确认人工上传")
                    return False, state

    # 4. verify_quark
    if "quark" not in enabled_channels:
        print("  [SKIP] verify_quark（渠道未启用）")
    elif is_done("verify_quark"):
        print("  [SKIP] verify_quark（已 passed）")
    else:
        print("  [RUN ] verify_quark")
        share_url = cfg.get("quark_share_url", release_notes.QUARK_SHARE)
        if dry_run:
            _mark_step(
                state_path,
                state,
                "verify_quark",
                "passed",
                details={"dry_run": True, "url": share_url, "expected_file": manifest_info["upload_name"]},
            )
        elif "verify_quark" in hooks:
            try:
                vq_detail = hooks["verify_quark"](share_url, manifest_info["upload_name"])
                if not vq_detail.get("ok"):
                    raise RuntimeError(vq_detail.get("error", "verify_quark failed"))
                _mark_step(state_path, state, "verify_quark", "passed", details=vq_detail)
            except Exception as exc:  # noqa: BLE001
                _mark_step(state_path, state, "verify_quark", "failed", error=str(exc))
                return False, state
        else:
            vq_detail = _check_quark_public_share(share_url, str(manifest_info["upload_name"]))
            if vq_detail.get("ok"):
                _mark_step(state_path, state, "verify_quark", "passed", details=vq_detail)
            else:
                msg = (
                    f"只读校验夸克公开分享页未直接确认到 {manifest_info['upload_name']}"
                    f"（原因：{vq_detail.get('error')}）。请在浏览器打开 {share_url} 确认新文件可见。"
                )
                if _prompt_manual_confirm(msg, auto_yes=auto_yes):
                    vq_detail["manual_confirmed"] = True
                    _mark_step(state_path, state, "verify_quark", "passed", details=vq_detail)
                else:
                    _mark_step(state_path, state, "verify_quark", "failed", error=str(vq_detail.get("error")))
                    return False, state

    # 5. upload_gitee
    gitee_verify_file = release_dir / "gitee-verify.json"
    if "gitee" not in enabled_channels:
        print("  [SKIP] upload_gitee（渠道未启用）")
    elif is_done("upload_gitee"):
        print("  [SKIP] upload_gitee（已 passed）")
    else:
        print("  [RUN ] upload_gitee")
        if dry_run:
            cmd = [
                sys.executable,
                "scripts/gitee_release.py",
                "--tag",
                clean_tag,
                "--manifest",
                str(resolved_manifest),
                "--push-git",
                "--notes-from-changelog",
                "--verify-download",
                "--dry-run",
            ]
            proc = subprocess.run(cmd, cwd=root)
            if proc.returncode != 0:
                _mark_step(state_path, state, "upload_gitee", "failed", error=f"exit {proc.returncode}")
                return False, state
            _mark_step(
                state_path,
                state,
                "upload_gitee",
                "passed",
                details={"dry_run": True, "file": manifest_info["upload_name"]},
            )
        elif "upload_gitee" in hooks:
            try:
                gt_detail = hooks["upload_gitee"](clean_tag, manifest_info)
                _mark_step(state_path, state, "upload_gitee", "passed", details=gt_detail)
            except Exception as exc:  # noqa: BLE001
                _mark_step(state_path, state, "upload_gitee", "failed", error=str(exc))
                return False, state
        else:
            cmd = [
                sys.executable,
                "scripts/gitee_release.py",
                "--tag",
                clean_tag,
                "--manifest",
                str(resolved_manifest),
                "--push-git",
                "--notes-from-changelog",
                "--verify-download",
                "--verify-retries",
                "2",
                "--verify-out",
                str(gitee_verify_file),
            ]
            proc = subprocess.run(cmd, cwd=root)
            gt_detail: dict[str, object] = {}
            if gitee_verify_file.is_file():
                gt_detail = json.loads(gitee_verify_file.read_text(encoding="utf-8"))
            if proc.returncode == 0:
                _mark_step(state_path, state, "upload_gitee", "passed", details=gt_detail)
            else:
                msg = (
                    f"Gitee 上传或匿名下载验活在重试后仍失败（exit {proc.returncode}）。"
                    f"请人工核验 Gitee Release {clean_tag} 附件与 SHA256 ({manifest_info['sha256']})。"
                )
                if _prompt_manual_confirm(msg, auto_yes=auto_yes):
                    gt_detail["manual_confirmed"] = True
                    _mark_step(state_path, state, "upload_gitee", "passed", details=gt_detail)
                else:
                    _mark_step(state_path, state, "upload_gitee", "failed", error=f"exit {proc.returncode}")
                    return False, state

    # 6. prune_gitee
    if "gitee" not in enabled_channels or skip_prune:
        print("  [SKIP] prune_gitee（渠道未启用或传入 --skip-prune）")
    elif is_done("prune_gitee"):
        print("  [SKIP] prune_gitee（已 passed）")
    else:
        print(f"  [RUN ] prune_gitee（保留最新 {keep_gitee} 版，严格不动 Git tag）")
        if dry_run:
            _mark_step(
                state_path,
                state,
                "prune_gitee",
                "passed",
                details={"dry_run": True, "keep": keep_gitee, "note": "仅删 Gitee Release，不动 Git tag"},
            )
        elif "prune_gitee" in hooks:
            try:
                pr_detail = hooks["prune_gitee"](keep_gitee)
                _mark_step(state_path, state, "prune_gitee", "passed", details=pr_detail)
            except Exception as exc:  # noqa: BLE001
                _mark_step(state_path, state, "prune_gitee", "failed", error=str(exc))
                return False, state
        else:
            cmd = [
                sys.executable,
                "scripts/gitee_release.py",
                "--tag",
                clean_tag,
                "--prune-keep",
                str(keep_gitee),
            ]
            proc = subprocess.run(cmd, cwd=root)
            if proc.returncode == 0:
                _mark_step(state_path, state, "prune_gitee", "passed", details={"keep": keep_gitee})
            else:
                _mark_step(state_path, state, "prune_gitee", "failed", error=f"exit {proc.returncode}")
                return False, state

    # 7. write_archive
    completion = {
        "version": manifest_info["version"],
        "tag": clean_tag,
        "commit": manifest_info["revision"],
        "release_date": manifest_info["release_date"],
        "analytics_upload_enabled": manifest_info["analytics"],
        "dry_run": dry_run,
        "local_apk": {
            "path": manifest_info["apk_path"],
            "upload_name": manifest_info["upload_name"],
            "bytes": manifest_info["bytes"],
            "abis": manifest_info["abis"],
            "sha256": manifest_info["sha256"],
        },
        "local_aab": manifest_info.get("local_aab"),
        "channels": {
            "github": state.get("steps", {}).get("check_github_release", {}).get("details", {}),
            "quark": {
                "upload": state.get("steps", {}).get("upload_quark", {}).get("details", {}),
                "verify": state.get("steps", {}).get("verify_quark", {}).get("details", {}),
            },
            "gitee": {
                "upload": state.get("steps", {}).get("upload_gitee", {}).get("details", {}),
                "prune": state.get("steps", {}).get("prune_gitee", {}).get("details", {}),
            },
        },
        "generated_at": now_iso_china(),
    }
    archive_path.parent.mkdir(parents=True, exist_ok=True)
    archive_path.write_text(json.dumps(completion, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    _mark_step(state_path, state, "write_archive", "passed", details={"path": str(archive_path)})
    print(f"\n=== release-publish 完成 ===\n  状态文件：{state_path}\n  归档文件：{archive_path}")
    return True, completion


def main(argv: Iterable[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="InkPaper 发版流水线编排脚本（Phase 1 & 2）")
    subparsers = parser.add_subparsers(dest="command", required=True)

    prep = subparsers.add_parser("prepare", help="升版并同步更新 pubspec.yaml 与中英文 README")
    prep.add_argument("version", help="目标版本号（如 1.1.160）")
    prep.add_argument("--build-number", type=int, default=None, help="目标构建号（默认当前 +1）")
    prep.add_argument("--date", default=None, help="发版日期 YYYY-MM-DD（默认今日东八区）")
    prep.add_argument("--scaffold", action="store_true", help="缺少目标版本时插入双语 CHANGELOG 空模板")
    prep.add_argument("--dry-run", action="store_true", help="仅打印变更摘要，不写入磁盘")
    prep.add_argument("--root", type=Path, default=ROOT, help="仓库根目录")

    chk = subparsers.add_parser("check", help="执行发版前全量门禁检查")
    chk.add_argument("--version", default=None, help="目标版本号（默认读 pubspec.yaml）")
    chk.add_argument("--with-fonts", action="store_true", help="追加双源字体校验")
    chk.add_argument("--strict-changelog", action="store_true", help="将日志 warning 视为失败")
    chk.add_argument("--dry-run", action="store_true", help="只跑轻量只读门禁，跳过耗时的全量测试")
    chk.add_argument("--root", type=Path, default=ROOT, help="仓库根目录")

    pub = subparsers.add_parser("publish", help="多渠道发布补齐与证据归档（支持断点续跑）")
    pub.add_argument("tag", help="目标标签（如 v1.1.160）")
    pub.add_argument("--manifest", default=None, help="本地正式包 manifest.json 路径（默认自动查最新 clean 包）")
    pub.add_argument("--channels", default="quark,gitee", help="逗号分隔的渠道列表，默认 quark,gitee")
    pub.add_argument("--keep-gitee", type=int, default=5, help="Gitee 保留最新 Release 数量（默认 5）")
    pub.add_argument("--skip-prune", action="store_true", help="跳过 Gitee 旧版清理")
    pub.add_argument("--wait-github", action="store_true", help="检查 GitHub Release 时等待构建完成")
    pub.add_argument("--resume", action="store_true", help="从 release-state.json 断点续跑")
    pub.add_argument("--dry-run", action="store_true", help="预演 7 步发布流程，不上传不删远端")
    pub.add_argument("--yes", action="store_true", help="人工确认卡点自动放行（慎用）")
    pub.add_argument("--root", type=Path, default=ROOT, help="仓库根目录")

    args = parser.parse_args(list(argv) if argv is not None else None)

    try:
        if args.command == "prepare":
            changes = run_prepare(
                root=args.root,
                version=args.version,
                build_number=args.build_number,
                date_text=args.date,
                scaffold=args.scaffold,
                dry_run=args.dry_run,
            )
            mode = "DRY-RUN（未写盘）" if args.dry_run else "已更新"
            print(f"=== release-prepare {mode} ===")
            for path, summary in changes:
                print(f"  {path}: {summary}")
            return 0

        if args.command == "check":
            ok, _ = run_check(
                root=args.root,
                version=args.version,
                with_fonts=args.with_fonts,
                strict_changelog=args.strict_changelog,
                dry_run=args.dry_run,
            )
            return 0 if ok else 1

        if args.command == "publish":
            channels = [c.strip() for c in args.channels.split(",") if c.strip()]
            ok, _ = run_publish(
                root=args.root,
                tag=args.tag,
                manifest_path=args.manifest,
                channels=channels,
                keep_gitee=args.keep_gitee,
                skip_prune=args.skip_prune,
                wait_github=args.wait_github,
                resume=args.resume,
                dry_run=args.dry_run,
                auto_yes=args.yes,
            )
            return 0 if ok else 1
    except ValueError as error:
        print(f"错误：{error}", file=sys.stderr)
        return 1

    return 2


if __name__ == "__main__":
    raise SystemExit(main())
