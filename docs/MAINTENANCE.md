# Maintenance

This document describes the project workflow for versioning, checks, builds, and releases.

## Version

`pubspec.yaml` is the source of truth for the application version.

```yaml
version: 1.1.117+10217
```

Do not duplicate the app version in platform files or Dart code. Flutter passes the version into the Android build metadata.

## CLI

Use the project CLI for repeatable local work:

```bash
dart tool/inkpaper.dart doctor
dart tool/inkpaper.dart verify
dart tool/inkpaper.dart verify --coverage
dart tool/inkpaper.dart store-check
dart tool/inkpaper.dart build android-debug
dart tool/inkpaper.dart build android-release
dart tool/inkpaper.dart release v1.1.117
dart tool/inkpaper.dart release v1.1.117 --sync-gitee
dart tool/inkpaper.dart release-gitee v1.1.117
```

The project ships Android only. Builds need an Android SDK and JDK 17; no other
platform targets exist in the repository.

`release` only creates and pushes the tag. `--sync-gitee` keeps running after
that: it waits for CI to build the APK, then copies the artifact to the Gitee
mirror (about half an hour; Ctrl-C and run `release-gitee` later if needed).
The APK is not uploaded from CI because runners reach Gitee at roughly 10 KB/s.
`release-gitee` needs Python 3 and resolves the Gitee token in this order:
`GITEE_TOKEN` environment variable, Windows Credential Manager
(`git:https://gitee.com`), then a local file. Never commit a token to the repo.

GitHub-side operations (push fallback, CI status, release assets) are shared
across projects through the `github-release-ops` skill (`gho` command); the
repo-level configuration lives in `.workbuddy/github.yaml`.

The shell entrypoint remains available for compatibility:

```bash
scripts/ci.sh all
```

## Continuous Integration

Pull requests and pushes run:

- Flutter dependency resolution.
- Static analysis.
- Automated tests.
- Secret scanning.
- Android APK build, and signed AAB build when `release_build` is enabled.

The release workflow publishes Android APK/AAB only.

## Store Compliance

Before submitting a commercial release to Google Play, check
[`docs/STORE_COMPLIANCE.md`](STORE_COMPLIANCE.md).

Required public URLs:

- Privacy Policy: https://inkpaper.cn/privacy.html
- User Agreement: https://inkpaper.cn/agreement.html
- Account and Data Deletion: https://inkpaper.cn/account-deletion.html

The in-app deletion path is `Settings > Account and Data Deletion`. Keep the
website pages and the in-app legal text aligned whenever the data flow changes.

## Release

Release flow:

1. Update `pubspec.yaml`.
2. Update `CHANGELOG.md` and `CHANGELOG.en.md` as user-facing notes only — follow the
   writing rules at the top of both files (no implementation detail, one change per line,
   bug fixes collapse into a single sentence).
3. Run `dart tool/inkpaper.dart store-check` and `dart tool/inkpaper.dart verify`.
4. Commit and push the changes.
5. Run `dart tool/inkpaper.dart release vX.Y.Z`.
6. Wait for the GitHub Actions Release workflow to finish.

The tag must match the version in `pubspec.yaml`. For `version: 1.1.117+10217`, the release tag is `v1.1.117`.

GitHub Actions publishes the release assets after all release jobs pass.

Release builds require these GitHub Actions secrets:

- `ANDROID_KEYSTORE_BASE64`
- `ANDROID_STORE_PASSWORD`
- `ANDROID_KEY_ALIAS`
- `ANDROID_KEY_PASSWORD`

The official cloud verification AppID and client AppKey are fixed in source so
local, CI, and cloud CLI builds all use the production backend by default.
Android release builds must have signing credentials and also verify the signing
certificate fingerprint and APK/AAB package certificates before publishing.

GitHub Releases host the test and manual-install APK. The Google Play
submission package is the signed AAB produced by the release workflow.

## Documentation

Keep these in sync when behavior changes:

- [`docs/development/LESSONS_LEARNED.md`](development/LESSONS_LEARNED.md) — every
  non-obvious trap hit during development (build, timestamps, widgets, sync,
  release). Add an entry whenever a bug takes more than a few minutes to
  diagnose; write it as symptom → cause → fix.
- [`docs/development/troubleshooting.md`](development/troubleshooting.md) — one-line
  symptom index pointing into the lessons file.
- [`CHANGELOG.md`](../CHANGELOG.md) / [`CHANGELOG.en.md`](../CHANGELOG.en.md) —
  user-facing only, no implementation detail.

## Security

Do not commit credentials, local configuration, private keys, certificates, user exports, or backup files. If a secret is exposed, revoke it and rotate the credential.

## Release channel completion

A GitHub Release alone does not complete a release. Keep the bundled fonts; the
1.1.155 downloadable-font experiment was cancelled and that version is skipped.

- GitHub hosts the full ARM/ARM64 APK and signed AAB.
- Quark hosts the same full APK in the existing shared release folder. Use the
  official Quark Drive tool, authorize the account when needed, upload only the
  versioned release APK, and inspect the existing public share after upload.
  Keep account grants, tokens, local tool state, and upload logs outside Git.
- Gitee mirrors the source, tag, and release notes. Its asset upload is a separate
  required step: use scripts/gitee_release.py with --dist and --assets. If the
  full APK exceeds Gitee's attachment limit, build a signed ARM64-only APK from
  the same release commit and keep the expected versioned asset filename.
- Check package version, signing certificate, ABIs, and bundled font files before
  uploading. After upload, verify file names and sizes through the public share
  and an anonymous Gitee APK request. Do not call a release complete merely
  because its release page or CI mirror job exists.

### Gitee attachment quota

The repository attachment quota is separate from the single-file size limit.
The 1.1.156 upload returned a 1 GB repository quota error even for its ARM64 APK.
Standing retention policy confirmed on 2026-12-05: after each successful release,
keep only the latest five published stable InkPaper releases on Gitee, ordered
by semantic version (not upload/update time). The user authorizes routine cleanup
of older Gitee release pages and their attachments without asking again. This
supersedes the earlier per-file approval requirement. Keep Git tags, source code,
Git history, and all GitHub releases/assets; Quark is outside this cleanup scope.

Before cleanup, enumerate all release pages (including API pagination), calculate
and record the five retained tags and the exact older release/attachment IDs,
confirm the corresponding GitHub releases and downloadable APK assets exist,
and verify the new Gitee APK has uploaded and passed anonymous download checks.
If the repository quota blocks the upload, remove only eligible older releases
outside the five newest versions to make space, after confirming their GitHub
copies. Never remove a retained version or broaden cleanup beyond Gitee releases.
Leave drafts, prereleases, and unrecognized version tags untouched for review.
Use release/attachment API endpoints, not Git tag deletion; verify removed
attachments no longer consume quota and the five retained releases still work.
Re-upload the current APK, then download its public URL without credentials and
compare the complete SHA-256 and byte count with the verified local package.

The 1.1.156 release also completed the first upload with the official Quark Drive
tool. The full GitHub APK was uploaded into the existing shared folder and was
visible through the unchanged application download link with matching size.
Public release notes list Quark and GitHub only; mirror verification stays in
maintenance records.

### GitHub retention and limits

Keep all GitHub release history as the long-term download archive. GitHub's
[official release documentation](https://docs.github.com/en/repositories/releasing-projects-on-github/about-releases)
(checked 2026-12-05) permits up to 1,000 assets per release, each smaller than
2 GiB, and states no total release-size or download-bandwidth limit. Gitee's
five-release policy does not apply to GitHub. These are release-asset limits,
not Git repository, Git LFS, or Actions artifact quotas.
