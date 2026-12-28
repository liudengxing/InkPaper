#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""在 Gitee 镜像仓创建 Release 并补传附件。

为什么需要它：GitHub Actions 的机房到 Gitee 只有约 10 KB/s 的上传带宽，
50 MB 的 APK 要跑一个多小时，所以 CI 里的 `publish_gitee.sh` 只负责代码、
tag 和 Release 本体，安装包一律由发版机器补传。

用法（令牌按「环境变量 → 系统凭据管理器 → .git/gitee_token → ~/.gitee_token」
顺序自动查找；凭据管理器里的 target 是 git:https://gitee.com）：

    python3 scripts/gitee_release.py --tag v1.1.85 \\
        --notes-from-github --apk-from-github

    # 刚打完 tag，CI 还在构建：--wait 会等到 APK 出现再下载上传
    python3 scripts/gitee_release.py --tag v1.1.85 \\
        --notes-from-github --apk-from-github --wait

    # 已把 APK 下到本地时
    python3 scripts/gitee_release.py --tag v1.1.85 \\
        --dist ./dist --assets InkPaper-v1.1.85-android.apk

- 该 tag 已有 Release 则复用，不重复创建
- 同名附件已存在则跳过（可重复执行）
- --apk-from-github 走 --mirror 前缀下载，国内直连 GitHub 基本拉不动
"""
from __future__ import annotations

import argparse
import hashlib
import http.client
import json
import os
import re
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

GITEE_API = 'https://gitee.com/api/v5'
GITHUB_API = 'https://api.github.com'
DEFAULT_MIRROR = 'https://ghfast.top'


# 本机代理（Clash 系）会拦部分非浏览器 UA 的 CONNECT 隧道，git 用 curl UA 可过；
# urllib 的 UA 只进后续 GET 不进 CONNECT，所以在 http.client 层也塞一份。
# 实测仍有环境被 502（可能是节点规则），被拦时改用 curl 兜底发版。
def _patch_tunnel_user_agent() -> None:
    original = http.client.HTTPConnection._tunnel

    def tunnel(self, *args, **kwargs):  # noqa: ANN001, ANN002, ANN003
        headers = getattr(self, '_tunnel_headers', None)
        if headers is not None:
            headers.setdefault('User-Agent', 'curl/8.9.1')
        return original(self, *args, **kwargs)

    http.client.HTTPConnection._tunnel = tunnel


_patch_tunnel_user_agent()


def _request(url, *, method='GET', headers=None, data=None, timeout=120):
    req = urllib.request.Request(url, data=data, method=method)
    for key, value in (headers or {}).items():
        req.add_header(key, value)
    # 本机代理（Clash 系）只放行浏览器/curl 的 User-Agent，git 与 python 的
    # 默认 UA 会被 CONNECT 隧道直接 502（2026-11-17 实测），所以伪装成 curl。
    req.add_header('User-Agent', 'curl/8.9.1')
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            return resp.status, resp.read()
    except urllib.error.HTTPError as e:
        return e.code, e.read()


def gitee_api(path, token, *, method='GET', body=None, owner, repo):
    url = GITEE_API + path
    if body is None:
        sep = '&' if '?' in path else '?'
        url += sep + 'access_token=' + urllib.parse.quote(token)
        headers = {}
    else:
        headers = {
            'Content-Type': 'application/json;charset=UTF-8',
            'Authorization': 'token ' + token,
        }
        body = json.dumps(body).encode('utf-8')
    status, raw = _request(url, method=method, headers=headers, data=body)
    try:
        return status, json.loads(raw or b'{}')
    except json.JSONDecodeError:
        return status, raw.decode('utf-8', 'replace')


def gitee_upload(token, owner, repo, release_id, path):
    """multipart/form-data 手写上传（标准库没有 requests）。"""
    name = os.path.basename(path)
    boundary = '----InkPaperBoundary7f3a91'
    head = (
        '--{b}\r\n'
        'Content-Disposition: form-data; name="file"; filename="{name}"\r\n'
        'Content-Type: application/octet-stream\r\n\r\n'
    ).format(b=boundary, name=name).encode('utf-8')
    tail = ('\r\n--{b}--\r\n'.format(b=boundary)).encode('utf-8')
    with open(path, 'rb') as f:
        payload = head + f.read() + tail

    url = '{base}/repos/{o}/{r}/releases/{rid}/attach_files'.format(
        base=GITEE_API, o=owner, r=repo, rid=release_id
    )
    status, raw = _request(
        url,
        method='POST',
        headers={
            'Authorization': 'token ' + token,
            'Content-Type': 'multipart/form-data; boundary=' + boundary,
        },
        data=payload,
        timeout=900,
    )
    try:
        return status, json.loads(raw or b'{}')
    except json.JSONDecodeError:
        return status, raw.decode('utf-8', 'replace')


def _credential_password(host, username=''):
    """从 git 凭据管理器取指定主机的密码/令牌。

    GitHub 与 Gitee 的令牌都存在 Windows 凭据管理器里（target 形如
    git:https://github.com），这里统一按主机名取，避免仓库里再放明文。
    """
    prompt = 'protocol=https\nhost=%s\n' % host
    if username:
        prompt += 'username=%s\n' % username
    prompt += '\n'
    try:
        proc = subprocess.run(
            ['git', 'credential', 'fill'],
            input=prompt,
            capture_output=True,
            text=True,
            timeout=20,
        )
    except (OSError, subprocess.SubprocessError):
        return ''
    for line in proc.stdout.splitlines():
        if line.startswith('password='):
            return line[len('password='):].strip()
    return ''


def _git_credential_token(repo_slug):
    """从 git 凭据管理器取 GitHub 令牌，避免匿名 60 次/小时的额度。"""
    return _credential_password('github.com', repo_slug.split('/')[0])


def resolve_gitee_token(args):
    if args.token:
        return args.token, '--token'
    env = os.environ.get('GITEE_TOKEN', '').strip()
    if env:
        return env, '环境变量 GITEE_TOKEN'
    # 首选系统凭据管理器：仓库里不再落明文令牌。
    stored = _credential_password('gitee.com')
    if stored:
        return stored, 'git 凭据管理器'
    candidates = [args.token_file] if args.token_file else []
    candidates += [
        os.path.join('.git', 'gitee_token'),
        os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', '.git', 'gitee_token'),
        os.path.expanduser(os.path.join('~', '.gitee_token')),
    ]
    for path in candidates:
        path = os.path.abspath(path)
        if os.path.isfile(path):
            with open(path, 'r', encoding='utf-8') as f:
                value = f.read().strip()
            if value:
                return value, path
    return '', ''


def resolve_github_token(args):
    if args.github_token:
        return args.github_token
    env = os.environ.get('GITHUB_TOKEN', '').strip()
    if env:
        return env
    return _git_credential_token(args.github_repo)


def github_release(tag, repo, token='', *, allow_missing=False):
    url = '{api}/repos/{repo}/releases/tags/{tag}'.format(
        api=GITHUB_API, repo=repo, tag=tag
    )
    headers = {'Authorization': 'Bearer ' + token} if token else {}
    status, raw = _request(url, headers=headers)
    if status == 404 and allow_missing:
        return None
    if status != 200:
        raise SystemExit(
            '读取 GitHub Release 失败（HTTP %s）：%s' % (status, raw[:300])
        )
    return json.loads(raw)


def wait_for_apk(tag, repo, token, timeout, interval):
    """等 GitHub Release 挂出 APK —— 发版后 CI 构建要二三十分钟。"""
    started = time.time()
    deadline = started + timeout
    attempt = 0
    while True:
        attempt += 1
        elapsed = int(time.time() - started)
        data = github_release(tag, repo, token, allow_missing=True)
        if data:
            apks = [
                a for a in (data.get('assets') or []) if a['name'].endswith('.apk')
            ]
            if apks:
                print(
                    '  [%d 分钟] Release 已挂出 %s（%.1f MB）'
                    % (elapsed // 60, apks[0]['name'], apks[0].get('size', 0) / 1024 / 1024)
                )
                return data
            print('  [%d 分钟] Release 已建，附件还没上传完' % (elapsed // 60))
        else:
            print('  [%d 分钟] 还没有 %s 的 Release' % (elapsed // 60, tag))
        if time.time() >= deadline:
            raise SystemExit(
                '等待超时（%d 分钟）。CI 可能失败或还没跑到 Android 构建，'
                '看看 https://github.com/%s/actions/workflows/release.yml'
                % (timeout // 60, repo)
            )
        time.sleep(interval)


def download(url, dest, expected_size=None):
    if os.path.exists(dest) and expected_size and os.path.getsize(dest) == expected_size:
        print('  已下载，跳过 %s' % os.path.basename(dest))
        return
    print('  下载 %s ...' % url)
    started = time.time()
    status, raw = _request(url, timeout=1800)
    if status != 200:
        raise SystemExit('下载失败（HTTP %s）：%s' % (status, url))
    with open(dest, 'wb') as f:
        f.write(raw)
    size = os.path.getsize(dest)
    print(
        '  -> %.1f MB，%d 秒'
        % (size / 1024 / 1024, max(1, int(time.time() - started)))
    )
    if expected_size and size != expected_size:
        raise SystemExit('大小不符：期望 %s，实际 %s' % (expected_size, size))


def sha256_file(path):
    digest = hashlib.sha256()
    with open(path, 'rb') as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b''):
            digest.update(chunk)
    return digest.hexdigest()


def parse_semver_tag(tag):
    match = re.fullmatch(r'v?(\d+)\.(\d+)\.(\d+)(?:\+(\d+))?', str(tag or '').strip())
    if not match:
        return None
    return tuple(int(part or 0) for part in match.groups())


def load_manifest_apk(manifest_path, expected_tag=None):
    """读取 build_android.py 产出的 manifest.json，定位 clean arm64-v8a APK。"""
    mp = Path(manifest_path)
    if not mp.is_file():
        raise ValueError('manifest 文件不存在：%s' % mp)
    data = json.loads(mp.read_text(encoding='utf-8'))
    if data.get('dirty') is not False:
        raise ValueError('manifest.json 显示 dirty=%s，拒绝发布脏工作区产物' % data.get('dirty'))
    version = str(data.get('version', '')).strip()
    if not version:
        raise ValueError('manifest.json 缺少 version 字段')
    sem_version = version.split('+', 1)[0]
    manifest_tag = 'v' + sem_version
    if expected_tag and expected_tag != manifest_tag:
        raise ValueError('manifest 版本 %s 与目标 tag %s 不一致' % (manifest_tag, expected_tag))

    apk_entry = None
    for artifact in data.get('artifacts') or []:
        name = str(artifact.get('file', ''))
        abis = list(artifact.get('abis') or [])
        if name.endswith('.apk') and abis == ['arm64-v8a']:
            apk_entry = artifact
            break
    if apk_entry is None:
        raise ValueError('manifest.json 中未找到 arm64-v8a APK 产物')

    apk_path = mp.parent / apk_entry['file']
    if not apk_path.is_file():
        raise ValueError('本地 APK 不存在：%s' % apk_path)
    actual_size = apk_path.stat().st_size
    expected_size = int(apk_entry.get('bytes', -1))
    if expected_size >= 0 and actual_size != expected_size:
        raise ValueError('APK 字节数与 manifest 不符：期望 %s，实际 %s' % (expected_size, actual_size))
    actual_sha = sha256_file(apk_path)
    expected_sha = str(apk_entry.get('sha256', '')).lower()
    if expected_sha and actual_sha.lower() != expected_sha:
        raise ValueError('APK SHA-256 与 manifest 不符：期望 %s，实际 %s' % (expected_sha, actual_sha))

    return {
        'manifest_path': str(mp),
        'version': version,
        'tag': manifest_tag,
        'release_date': str(data.get('release_date', '')),
        'revision': str(data.get('revision', '')),
        'analytics': bool(data.get('analytics', False)),
        'apk_path': str(apk_path),
        'upload_name': 'InkPaper-%s-android.apk' % manifest_tag,
        'bytes': actual_size,
        'sha256': actual_sha,
        'abis': list(apk_entry.get('abis') or []),
    }


def verify_anonymous_download(url, expected_bytes, expected_sha256, *, retries=2, timeout=300):
    """无鉴权 GET 拉取已上传附件，校验字节数与 SHA-256。"""
    last_error = ''
    for attempt in range(1, retries + 2):
        try:
            status, raw = _request(url, method='GET', headers={}, timeout=timeout)
            if status != 200:
                last_error = 'HTTP %s' % status
            else:
                actual_bytes = len(raw)
                actual_sha = hashlib.sha256(raw).hexdigest()
                bytes_ok = (expected_bytes is None) or (actual_bytes == expected_bytes)
                sha_ok = (not expected_sha256) or (actual_sha.lower() == expected_sha256.lower())
                if bytes_ok and sha_ok:
                    return {
                        'ok': True,
                        'url': url,
                        'attempts': attempt,
                        'bytes': actual_bytes,
                        'sha256': actual_sha,
                    }
                last_error = '校验不符（bytes=%s/%s, sha256=%s/%s）' % (
                    actual_bytes, expected_bytes, actual_sha[:12], (expected_sha256 or '')[:12]
                )
        except Exception as exc:  # noqa: BLE001
            last_error = str(exc)
        if attempt <= retries:
            time.sleep(2)
    return {
        'ok': False,
        'url': url,
        'attempts': retries + 1,
        'error': last_error,
    }


def select_releases_to_prune(releases, keep):
    """按语义版本降序保留最新 keep 个 Gitee Release，返回待删列表（严格不删 Git tag）。"""
    if keep < 0:
        raise ValueError('--prune-keep 不能为负数')
    scored = []
    for rel in releases:
        key = parse_semver_tag(rel.get('tag_name'))
        if key is None:
            continue
        scored.append((key, rel))
    scored.sort(key=lambda item: item[0], reverse=True)
    return [rel for _, rel in scored[keep:]]


def list_gitee_releases(token, owner, repo, *, per_page=100, max_pages=10):
    items = []
    for page in range(1, max_pages + 1):
        status, data = gitee_api(
            '/repos/{o}/{r}/releases?page={p}&per_page={n}'.format(
                o=owner, r=repo, p=page, n=per_page
            ),
            token,
            owner=owner,
            repo=repo,
        )
        if status != 200 or not isinstance(data, list):
            raise RuntimeError('列出 Gitee Release 失败（HTTP %s）：%s' % (status, str(data)[:300]))
        items.extend(data)
        if len(data) < per_page:
            break
    return items


def prune_gitee_releases(token, owner, repo, keep, *, dry_run=False):
    """只删除超出保留数量的旧 Gitee Release，绝不删除任何 Git tag。"""
    releases = list_gitee_releases(token, owner, repo)
    to_delete = select_releases_to_prune(releases, keep)
    report = {
        'keep': keep,
        'total_releases': len(releases),
        'dry_run': dry_run,
        'deleted': [],
        'planned': [r.get('tag_name') for r in to_delete],
        'failed': [],
    }
    if dry_run or not to_delete:
        return report

    for rel in to_delete:
        rel_id = rel.get('id')
        tag_name = rel.get('tag_name')
        status, detail = gitee_api(
            '/repos/{o}/{r}/releases/{rid}'.format(o=owner, r=repo, rid=rel_id),
            token,
            method='DELETE',
            owner=owner,
            repo=repo,
        )
        if status in (200, 204):
            report['deleted'].append(tag_name)
        else:
            report['failed'].append({'tag': tag_name, 'status': status, 'detail': str(detail)[:200]})
    return report


def load_notes_from_changelog(tag, changelog_path=None):
    """从本地 CHANGELOG.md 生成指定 tag 的发布说明（不访问 GitHub API）。"""
    version = tag.lstrip('v').strip()
    scripts_dir = str(Path(__file__).resolve().parent)
    if scripts_dir not in sys.path:
        sys.path.insert(0, scripts_dir)
    import release_notes  # noqa: PLC0415

    target = Path(changelog_path) if changelog_path else (
        Path(__file__).resolve().parent.parent / 'CHANGELOG.md'
    )
    changelog = target.read_text(encoding='utf-8')
    sections = release_notes.parse_sections(changelog)
    if version not in sections:
        raise RuntimeError('CHANGELOG.md 中未找到版本 %s 的发布说明' % version)
    body = sections[version] or ('InkPaper ' + version)
    return body + '\n\n' + release_notes.download_block(version)


def push_git_to_gitee(token, owner, repo, tag, *, dry_run=False):
    """将本地 main 与指定 tag 同步推送到 Gitee（临时 URL，不写入 .git/config）。"""
    root = Path(__file__).resolve().parent.parent
    refspecs = []
    has_main = subprocess.run(
        ['git', 'rev-parse', '--verify', '--quiet', 'refs/heads/main'],
        cwd=root,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    ).returncode == 0
    if has_main:
        refspecs.append('+refs/heads/main:refs/heads/main')
    has_tag = subprocess.run(
        ['git', 'rev-parse', '--verify', '--quiet', 'refs/tags/' + tag],
        cwd=root,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    ).returncode == 0
    if has_tag:
        refspecs.append('+refs/tags/%s:refs/tags/%s' % (tag, tag))
    elif not dry_run:
        raise RuntimeError('本地不存在标签 %s，无法推送到 Gitee' % tag)

    if dry_run:
        return {'dry_run': True, 'refspecs': refspecs, 'pushed': [], 'failed': []}

    remote_url = 'https://%s:%s@gitee.com/%s/%s.git' % (
        urllib.parse.quote(owner, safe=''),
        urllib.parse.quote(token, safe=''),
        owner,
        repo,
    )
    pushed = []
    failed = []
    for refspec in refspecs:
        ok = False
        last_err = ''
        for attempt in range(1, 4):
            print('  git push gitee %s（第 %d 次）' % (refspec, attempt))
            proc = subprocess.run(
                [
                    'git',
                    '-c',
                    'http.lowSpeedLimit=1024',
                    '-c',
                    'http.lowSpeedTime=120',
                    'push',
                    remote_url,
                    refspec,
                ],
                cwd=root,
                capture_output=True,
                text=True,
                encoding='utf-8',
                errors='replace',
            )
            if proc.returncode == 0:
                ok = True
                break
            err = (proc.stderr or proc.stdout or '').replace(token, '***').replace(
                urllib.parse.quote(token, safe=''), '***'
            )
            last_err = err.strip()[:300]
            print('  .. 第 %d 次失败：%s' % (attempt, last_err))
            if attempt < 3:
                time.sleep(10)
        if ok:
            pushed.append(refspec)
        else:
            failed.append({'refspec': refspec, 'error': last_err})
    return {'dry_run': False, 'refspecs': refspecs, 'pushed': pushed, 'failed': failed}


def main():
    parser = argparse.ArgumentParser(description='向 Gitee 镜像仓补传发布附件')
    parser.add_argument('--tag', required=True, help='如 v1.1.85')
    parser.add_argument('--name', default=None, help='Release 标题，默认 InkPaper <tag>')
    parser.add_argument('--token', default='', help='Gitee 令牌，默认自动查找')
    parser.add_argument('--token-file', default='', help='指定存令牌的文件')
    parser.add_argument('--owner', default='liudengxing233')
    parser.add_argument('--repo', default='ink-paper')
    parser.add_argument(
        '--github-repo',
        default='liudengxing/InkPaper',
        help='取发布说明与 APK 的 GitHub 仓库',
    )
    parser.add_argument('--github-token', default='', help='GitHub 令牌，默认自动查找')
    parser.add_argument(
        '--mirror',
        default=DEFAULT_MIRROR,
        help='GitHub 下载加速前缀，传空字符串表示直连',
    )
    parser.add_argument('--notes-from-github', action='store_true')
    parser.add_argument(
        '--notes-from-changelog',
        action='store_true',
        help='从本地 CHANGELOG.md 生成 Release 说明（不依赖 GitHub API）',
    )
    parser.add_argument(
        '--push-git',
        action='store_true',
        help='先将本地 main 分支与目标 tag 推送到 Gitee 镜像仓',
    )
    parser.add_argument(
        '--apk-from-github',
        action='store_true',
        help='从 GitHub Release 拉 *.apk 后再上传',
    )
    parser.add_argument(
        '--wait',
        action='store_true',
        help='等 GitHub Release 挂出 APK 再继续（CI 还在构建时用）',
    )
    parser.add_argument('--wait-timeout', type=int, default=3600, help='等待上限，秒')
    parser.add_argument('--wait-interval', type=int, default=60, help='轮询间隔，秒')
    parser.add_argument('--dist', default='dist', help='本地附件目录')
    parser.add_argument('--assets', nargs='*', default=None, help='指定要上传的文件名')
    parser.add_argument('--manifest', default='', help='读取 build_android.py 产出的 manifest.json 直传本地 arm64-v8a APK')
    parser.add_argument('--verify-download', action='store_true', help='上传后匿名下载校验字节数与 SHA-256')
    parser.add_argument('--verify-retries', type=int, default=2, help='匿名下载校验失败重试次数（默认 2）')
    parser.add_argument('--verify-out', default='', help='将下载验活与清理结果写入指定 JSON 文件')
    parser.add_argument('--prune-keep', type=int, default=None, help='保留最新 N 个 Gitee Release（只删 Release，不动 Git tag）')
    parser.add_argument('--dry-run', action='store_true', help='仅预演计划，不上传或删除任何远端资源')
    args = parser.parse_args()

    manifest_info = None
    if args.manifest:
        try:
            manifest_info = load_manifest_apk(args.manifest, expected_tag=args.tag)
        except ValueError as exc:
            raise SystemExit('manifest 校验失败：%s' % exc)
        print('已加载本地正式包：%s (%s, %.1f MB, SHA256 %s)' % (
            manifest_info['upload_name'],
            manifest_info['version'],
            manifest_info['bytes'] / 1024 / 1024,
            manifest_info['sha256'],
        ))

    if args.dry_run and not args.token and not os.environ.get('GITEE_TOKEN'):
        token, token_source = '', 'dry-run'
    else:
        token, token_source = resolve_gitee_token(args)
        if not token and not args.dry_run:
            raise SystemExit(
                '缺少 Gitee 令牌。三种给法任选一种：\n'
                '  1. 环境变量 GITEE_TOKEN\n'
                '  2. 写入 .git/gitee_token（不会进版本库）\n'
                '  3. --token <令牌>'
            )

    tag = args.tag
    name = args.name or ('InkPaper ' + tag)
    notes = None
    gh = None
    gh_token = ''
    result_summary = {
        'tag': tag,
        'dry_run': args.dry_run,
        'manifest': manifest_info,
        'push_git': None,
        'verify_download': None,
        'prune': None,
    }

    if args.dry_run:
        print('=== gitee_release --dry-run ===')
        print('目标仓库：%s/%s | tag：%s' % (args.owner, args.repo, tag))
        if args.push_git:
            git_report = push_git_to_gitee(token, args.owner, args.repo, tag, dry_run=True)
            result_summary['push_git'] = git_report
            print('将推送 Git 引用：%s' % (', '.join(git_report['refspecs']) or '无'))
        if args.notes_from_changelog:
            notes = load_notes_from_changelog(tag)
            print('将从本地 CHANGELOG.md 生成 Release 说明（%d 字）' % len(notes))
        if manifest_info:
            print('将上传：%s <- %s' % (manifest_info['upload_name'], manifest_info['apk_path']))
        elif args.assets:
            print('将上传：%s（目录：%s）' % (', '.join(args.assets), args.dist))
        if args.verify_download:
            print('上传后将执行匿名下载验活（最多重试 %d 次）' % args.verify_retries)
        if args.prune_keep is not None:
            if token:
                prune_report = prune_gitee_releases(token, args.owner, args.repo, args.prune_keep, dry_run=True)
                result_summary['prune'] = prune_report
                print('旧版 Release 清理预演（保留 %d 版，不动 Git tag）：待删 %s' % (
                    args.prune_keep, prune_report['planned'] or '无'
                ))
            else:
                print('旧版 Release 清理预演（保留 %d 版，不动 Git tag）：无令牌跳过线上查询' % args.prune_keep)
        if args.verify_out:
            out_path = Path(args.verify_out)
            out_path.parent.mkdir(parents=True, exist_ok=True)
            out_path.write_text(json.dumps(result_summary, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
        return 0

    if args.wait or args.notes_from_github or args.apk_from_github:
        gh_token = resolve_github_token(args)
    if args.wait:
        print('等待 GitHub Release %s 的 APK（最长 %d 分钟，每 %d 秒查一次）'
              % (tag, args.wait_timeout // 60, args.wait_interval))
        gh = wait_for_apk(
            tag, args.github_repo, gh_token, args.wait_timeout, args.wait_interval
        )
    elif args.notes_from_github or args.apk_from_github:
        gh = github_release(tag, args.github_repo, gh_token)
        print('GitHub Release: %s' % tag)

    if args.notes_from_github:
        notes = gh.get('body') or ''
        print('  发布说明 %d 字（来自 GitHub）' % len(notes))
    elif args.notes_from_changelog:
        notes = load_notes_from_changelog(tag)
        print('  发布说明 %d 字（来自本地 CHANGELOG.md）' % len(notes))

    if args.push_git:
        print('== 同步代码与标签到 gitee.com/%s/%s ==' % (args.owner, args.repo))
        git_report = push_git_to_gitee(token, args.owner, args.repo, tag)
        result_summary['push_git'] = git_report
        if git_report['failed']:
            raise SystemExit('推送 Git 引用到 Gitee 失败：%s' % git_report['failed'])

    upload_items = []
    if manifest_info:
        upload_items.append((manifest_info['upload_name'], manifest_info['apk_path'], manifest_info['bytes'], manifest_info['sha256']))
    for fn in (args.assets or []):
        src = os.path.join(args.dist, fn)
        upload_items.append((fn, src, os.path.getsize(src) if os.path.exists(src) else None, sha256_file(src) if os.path.exists(src) else ''))
    if args.apk_from_github:
        os.makedirs(args.dist, exist_ok=True)
        for asset in gh.get('assets') or []:
            if not asset['name'].endswith('.apk'):
                continue
            url = asset['browser_download_url']
            if args.mirror:
                url = '%s/%s' % (args.mirror.rstrip('/'), url)
            dest = os.path.join(args.dist, asset['name'])
            download(url, dest, asset.get('size'))
            upload_items.append((asset['name'], dest, os.path.getsize(dest), sha256_file(dest)))

    if not upload_items:
        print('没有指定要上传的附件，只同步 Release 信息')

    path = '/repos/{o}/{r}/releases/tags/{t}'.format(o=args.owner, r=args.repo, t=tag)
    status, detail = gitee_api(path, token, owner=args.owner, repo=args.repo)
    if status == 200 and isinstance(detail, dict) and detail.get('id'):
        release_id = detail['id']
        print('复用已有 Release id=%s（令牌来源：%s）' % (release_id, token_source))
    else:
        status, detail = gitee_api(
            '/repos/{o}/{r}/releases'.format(o=args.owner, r=args.repo),
            token,
            method='POST',
            owner=args.owner,
            repo=args.repo,
            body={
                'tag_name': tag,
                'name': name,
                'body': notes or '',
                'prerelease': False,
                'target_commitish': 'main',
            },
        )
        if status not in (200, 201):
            raise SystemExit('创建 Release 失败（HTTP %s）：%s' % (status, str(detail)[:500]))
        release_id = detail['id']
        print('创建 Release id=%s（令牌来源：%s）' % (release_id, token_source))

    if notes is not None:
        status, _ = gitee_api(
            '/repos/{o}/{r}/releases/{rid}'.format(o=args.owner, r=args.repo, rid=release_id),
            token,
            method='PATCH',
            owner=args.owner,
            repo=args.repo,
            # 必须同时带 tag_name 和 name，少一个 Gitee 就返回 400。
            body={'tag_name': tag, 'name': name, 'body': notes},
        )
        print('更新说明 status=%s' % status)

    status, detail = gitee_api(
        '/repos/{o}/{r}/releases/{rid}'.format(o=args.owner, r=args.repo, rid=release_id),
        token,
        owner=args.owner,
        repo=args.repo,
    )
    existing = {a.get('name') for a in (detail.get('assets') or [])} if status == 200 else set()

    failed = []
    for fn, src, _, _ in upload_items:
        if not os.path.exists(src):
            print('跳过（文件不存在）%s' % src)
            failed.append(fn)
            continue
        if fn in existing:
            print('已存在，跳过 %s' % fn)
            continue
        size_mb = os.path.getsize(src) / 1024 / 1024
        print('上传 %s (%.1f MB) ...' % (fn, size_mb))
        started = time.time()
        status, res = gitee_upload(token, args.owner, args.repo, release_id, src)
        print(
            '  status=%s，%d 秒，%s'
            % (status, int(time.time() - started), str(res)[:300])
        )
        if status not in (200, 201):
            failed.append(fn)

    status, detail = gitee_api(path, token, owner=args.owner, repo=args.repo)
    print('\n== Gitee Release ==')
    print('tag : %s' % detail.get('tag_name'))
    print('name: %s' % detail.get('name'))
    if detail.get('html_url'):
        print('html: %s' % detail['html_url'])
    result_summary['html_url'] = detail.get('html_url', '')
    asset_map = {}
    for asset in detail.get('assets') or []:
        aname = asset.get('name')
        aurl = asset.get('browser_download_url')
        asset_map[aname] = aurl
        print('  asset: %s -> %s' % (aname, aurl))

    if args.verify_download and upload_items:
        verify_results = []
        for fn, _, exp_bytes, exp_sha in upload_items:
            dl_url = asset_map.get(fn)
            if not dl_url:
                verify_results.append({'file': fn, 'ok': False, 'error': 'Release 中未找到附件下载 URL'})
                failed.append(fn)
                continue
            print('匿名下载验活 %s ...' % fn)
            vr = verify_anonymous_download(dl_url, exp_bytes, exp_sha, retries=args.verify_retries)
            vr['file'] = fn
            verify_results.append(vr)
            if vr['ok']:
                print('  [OK] bytes=%s sha256=%s (attempts=%d)' % (vr['bytes'], vr['sha256'], vr['attempts']))
            else:
                print('  [FAIL] %s（重试 %d 次后失败，请人工复核）' % (vr['error'], vr['attempts']))
                failed.append(fn)
        result_summary['verify_download'] = verify_results

    if args.prune_keep is not None:
        prune_report = prune_gitee_releases(token, args.owner, args.repo, args.prune_keep, dry_run=args.dry_run)
        result_summary['prune'] = prune_report
        print('旧版 Release 清理（保留 %d 版，不动 Git tag）：deleted=%s failed=%s' % (
            args.prune_keep, prune_report['deleted'], prune_report['failed']
        ))
        if prune_report['failed']:
            failed.append('prune')

    if args.verify_out:
        out_path = Path(args.verify_out)
        out_path.parent.mkdir(parents=True, exist_ok=True)
        out_path.write_text(json.dumps(result_summary, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')

    return 1 if failed else 0


if __name__ == '__main__':
    sys.exit(main())
