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

The current source has passed Android device installation checks. See the release page for public downloads.

## Features

- Local notes that stay offline by default, plus "Import from Memos" for migrating old notes.
- Attachments downloaded during import work offline; ordinary external links in note content still need a network connection.
- Markdown rendering, todos, links, images, and tags.
- Hierarchical tags such as `#work/projectA`.
- Full-text search, pinning, reminders, and random review.
- Random Walk follows related notes offline, lets you go back a step, and summarizes your path.
- Swipe left on a home card to find related notes offline and see what connects them.
- Image upload, preview, saving, and multi-image browsing with WeChat Moments-style **dynamic image grids** (4 images as `2×2`, 3 as `1×3`, 5+ as a 9-grid across Android and Windows).
- **WebDAV bidirectional sync**: 16-shard gzip snapshot initialization, per-note delta sync, batched zip packing for small assets, dual-version conflict preservation, delete propagation with remote trash archiving, Jianguoyun low-request mode, and 25-minute silent cooldown auto-resume after rate limiting. Both Android and Windows share the engine and run scheduled bidirectional sync while keeping legacy one-way backup/restore (`notes.json`). See [WebDAV Bidirectional Sync Design (Chinese)](docs/sync/WEBDAV_SYNC_DESIGN.md).
- **Windows desktop**: three-theme light-card workbench (Pure White / Warm Paper / Ink Night), single-canvas Live Preview Markdown editor, paper-left block handles with drag & `Alt+↑/↓` reordering, edit history snapshots, custom fonts, and refined title-bar logo & taskbar icon rendering.
- Import from Flomo, WeRead, and other sources, plus "Import from Memos".
- Android system share targets.
- Quick-note and random-review widgets.
- AI-assisted writing, custom prompts, and six AI Insight lenses with an optional analysis summary.
- Chinese and English UI.
- Android releases ship as APK and AAB; Windows desktop ships as Setup EXE and Portable ZIP.

Pull down at the top of the home feed to open **AI Insights, Random Walk, or Random Review**. Random Walk is also available in the sidebar. Candidate cards reserve five lines for the note preview. Open a card to see why it was suggested and expand the full note in place.

## Download

To see the interface and feature overview first, open the [InkPaper landing page](https://liudengxing.github.io/InkPaper/) — it has screenshots and links to every download channel.

Release assets are published on [Gitee Releases](https://gitee.com/liudengxing233/ink-paper/releases) (recommended from mainland China) and mirrored to [GitHub Releases](https://github.com/liudengxing/InkPaper/releases); both carry the same files.

CI mirrors the repository, tags, and release notes to Gitee. The release machine uploads the APK afterwards, and GitHub carries the AAB. The app checks Gitee first and falls back to GitHub. The update dialog offers Quark Drive, Gitee, and GitHub for downloads. Use the command below to clone from the Gitee mirror.

```bash
git clone https://gitee.com/liudengxing233/ink-paper.git
```

Android APKs on GitHub Releases are for manual installation and test distribution; Google Play submission uses the signed AAB generated by the release workflow.
Windows desktop source is included in this repository and supports local builds.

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
