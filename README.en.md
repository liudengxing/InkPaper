# 小纸 (InkPaper)

InkPaper is a local-first note-taking app for **Android and Windows desktop**, storing notes in plain Markdown. Notes live on your device so you can write offline. If you used Memos before, "Import from Memos" under Backup & Import reads your old notes into the app once; attachments downloaded during that import stay available offline, while ordinary external links in note content still need a network connection. The app supports Live Preview Markdown rendering, dynamic image grids, tags, reminders, search, WebDAV bidirectional sync alongside manual backups, import/export, system sharing, widgets, and optional AI-assisted writing.

<p>
  <a href="https://github.com/liudengxing/InkPaper/releases/latest"><picture><source media="(prefers-color-scheme: dark)" srcset="marketing/readme-buttons/en-download-dark.svg"><img alt="Latest Release" src="marketing/readme-buttons/en-download-light.svg" height="28"></picture></a>&nbsp;
  <a href="https://github.com/liudengxing/InkPaper/releases/latest"><picture><source media="(prefers-color-scheme: dark)" srcset="marketing/readme-buttons/en-windows-dark.svg"><img alt="Windows Desktop" src="marketing/readme-buttons/en-windows-light.svg" height="28"></picture></a>&nbsp;
  <a href="https://liudengxing.github.io/InkPaper/#features"><picture><source media="(prefers-color-scheme: dark)" srcset="marketing/readme-buttons/en-demo-dark.svg"><img alt="Live Demo" src="marketing/readme-buttons/en-demo-light.svg" height="28"></picture></a>&nbsp;
  <a href="https://liudengxing.github.io/InkPaper/"><picture><source media="(prefers-color-scheme: dark)" srcset="marketing/readme-buttons/en-landing-dark.svg"><img alt="Landing Page" src="marketing/readme-buttons/en-landing-light.svg" height="28"></picture></a>&nbsp;
  <a href="https://github.com/liudengxing/InkPaper/issues"><picture><source media="(prefers-color-scheme: dark)" srcset="marketing/readme-buttons/en-issues-dark.svg"><img alt="Issues" src="marketing/readme-buttons/en-issues-light.svg" height="28"></picture></a>&nbsp;
  <a href="README.md"><picture><source media="(prefers-color-scheme: dark)" srcset="marketing/readme-buttons/lang-zh-dark.svg"><img alt="中文" src="marketing/readme-buttons/lang-zh-light.svg" height="28"></picture></a>
</p>

## Current Version

`1.2.0`

Android and Windows desktop installers are published on the release pages. Ongoing editor polish and cross-platform performance optimizations on `main` are queued for the next release.

### Completed on `main` (Queued for Next Release)

| Item | Status | Notes |
|---|---|---|
| Local MCP Server (Windows desktop) | ✅ Merged to `main` | Built-in Streamable HTTP MCP server with 18 tools (12 read-only + 6 write, including on-demand `get_note_image` and bidirectional `link_notes`) and `annual_letter` prompt; supports `includedTags` allowlist, one-click connection test, auto-write for Claude Desktop / Cursor configs, tray quick status, and a 2 MB request body limit. Paired with [skills/inkpaper/SKILL.md](skills/inkpaper/SKILL.md). |

## Features

- Local notes that stay offline by default, plus one-way import from **Obsidian, Flomo, WeRead**, and **Memos**.
- Attachments downloaded during import work offline; ordinary external links in note content still need a network connection.
- Markdown rendering, todos, links, images, videos, audio recordings, and hierarchical tags such as `#work/projectA`.
- **Offline voice notes**: on-device streaming/offline speech-to-text with downloadable Chinese and multilingual models, pause/resume, audio playback, re-transcription, and backup inclusion.
- Full-text search, pinning, reminders, App Lock (PIN / pattern / biometrics), and random review.
- Random Walk follows related notes offline, lets you go back a step, and summarizes your path.
- Swipe left on a home card to find related notes offline and see what connects them.
- Image upload, preview, saving, Live Photo playback, and multi-image browsing with WeChat Moments-style **dynamic image grids** (4 images as `2×2`, 3 as `1×3`, 5+ as a 9-grid across Android and Windows).
- **WebDAV bidirectional sync**: 16-shard gzip snapshot initialization, per-note delta sync, batched zip packing for small assets, dual-version conflict preservation with diff resolution, delete propagation with remote trash archiving, Jianguoyun low-request mode, and 25-minute silent cooldown auto-resume after rate limiting. Both Android and Windows share the engine and run scheduled bidirectional sync while keeping legacy one-way backup/restore (`notes.json`). See [WebDAV Bidirectional Sync Design (Chinese)](docs/sync/WEBDAV_SYNC_DESIGN.md).
- **Windows desktop**: three-theme light-card workbench (Pure White / Warm Paper / Ink Night), single-canvas Live Preview Markdown editor, paper-left block handles with drag & `Alt+↑/↓` reordering, multi-tabs, command palette, system tray & global hotkeys, edit history snapshots, and custom fonts.
- **Local MCP Server (Windows desktop)**: in-process Streamable HTTP server bound to `127.0.0.1` with 18 tools (12 read-only + 6 write), Cognitive Map, six-lens Insights, `annual_letter` prompt, tag allowlist, and tray quick status. See [MCP Server Design (Chinese)](docs/mcp/MCP_SERVER_DESIGN.md).
- Android system share targets, plus quick-note, activity-trend, and random-review widgets.
- AI-assisted writing, Ask Notes, seasonal **Annual Letter** (with file export), custom prompts, and six AI Insight lenses with an optional analysis summary.
- Chinese and English UI.
- Android releases ship as APK and AAB; Windows desktop ships as Setup EXE and Portable ZIP.

Pull down at the top of the home feed to open **AI Insights, Random Walk, or Random Review**. Random Walk is also available in the sidebar. Candidate cards reserve five lines for the note preview. Open a card to see why it was suggested and expand the full note in place.

### Connect External AI (MCP + Skill)

Connect InkPaper on Windows desktop to external AI clients in 3 steps:

1. Enable the local server under **Laboratory → MCP Service** (read-only by default; enable write access or tag allowlist as needed).
2. Auto-write or copy the config for **Claude Desktop / Cursor / Antigravity**, and verify with the one-click connection test.
3. Import the companion [skills/inkpaper/SKILL.md](skills/inkpaper/SKILL.md) so the AI follows two-stage reading, on-demand image fetching, and citation rules.

## Download

To see the interface and feature overview first, open the [InkPaper landing page](https://liudengxing.github.io/InkPaper/) — it has screenshots and links to every download channel.

Release assets are published on [GitHub Releases](https://github.com/liudengxing/InkPaper/releases) (Android APK/AAB and Windows Setup EXE / Portable ZIP) and mirrored to [Gitee Releases](https://gitee.com/liudengxing233/ink-paper/releases) (recommended from mainland China) as well as Quark Drive.

Repository commits, tags, release notes, and Android APKs are synced to Gitee via local release scripts, while GitHub Actions builds and publishes both Android and Windows release artifacts. The app checks Gitee first and falls back to GitHub. The update dialog offers Quark Drive, Gitee, and GitHub for downloads. Use the command below to clone from the Gitee mirror.

```bash
git clone https://gitee.com/liudengxing233/ink-paper.git
```

Android APKs on GitHub Releases are for manual installation and test distribution; Google Play submission uses the signed AAB generated by the release workflow. Windows users can install with Setup EXE or extract and run Portable ZIP directly.

## Development

See the [Chinese README](README.md#开发) for setup and release commands, and the [development roadmap](README.md#当前版本开发进度) for work in progress.

## Documentation

- [WebDAV Bidirectional Sync Design (Chinese)](docs/sync/WEBDAV_SYNC_DESIGN.md)
- [English changelog](CHANGELOG.en.md)
- [Store compliance checklist](.github/STORE_COMPLIANCE.md)
- [Security policy](.github/SECURITY.md)
- [Contributing](.github/CONTRIBUTING.md)

## Legal and privacy

For privacy, user terms, and account or data deletion, see the [privacy policy](https://inkpaper.cn/privacy.html), [user agreement](https://inkpaper.cn/agreement.html), and [data deletion page](https://inkpaper.cn/account-deletion.html). See the [security policy](.github/SECURITY.md) for vulnerability reporting.

## License

InkPaper is released under the MIT License. See [LICENSE](LICENSE).
