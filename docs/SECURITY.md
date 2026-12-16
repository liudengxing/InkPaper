# Security Policy

## 🔒 Reporting a Vulnerability

The InkPaper team takes security seriously. We appreciate your efforts to responsibly disclose your findings.

### How to Report

**Please DO NOT report security vulnerabilities through public GitHub issues.**

Instead, please report security vulnerabilities by emailing:

📧 **[rsbgbn@126.com](mailto:rsbgbn@126.com)**

Include the following information in your report:

- Type of issue (e.g., buffer overflow, SQL injection, cross-site scripting, etc.)
- Full paths of source file(s) related to the manifestation of the issue
- The location of the affected source code (tag/branch/commit or direct URL)
- Any special configuration required to reproduce the issue
- Step-by-step instructions to reproduce the issue
- Proof-of-concept or exploit code (if possible)
- Impact of the issue, including how an attacker might exploit it

### What to Expect

- **Initial Response**: You should receive a response within 48 hours
- **Status Updates**: We will keep you informed about the progress
- **Fix Timeline**: We aim to fix critical vulnerabilities within 7 days
- **Credit**: We will publicly credit you for responsibly disclosing the issue (unless you prefer to remain anonymous)

---

## Supported versions

Security fixes target the current stable Android release. Update from the official release channels before reporting an issue; include the exact affected version and build.

## Data and optional services

Notes are stored locally. User-initiated imports, WebDAV backups, AI requests and feedback can involve external services; their data scopes depend on the chosen feature and configuration. A local-first design does not mean every feature is offline or sends no data.

Memos is a one-time, read-only import source. This repository does not currently document Memos as background bidirectional synchronization. Do not include server credentials or private notes in public reports.

This security-reporting policy is not the complete application privacy policy. See the [published privacy policy](https://inkpaper.cn/privacy.html) and the relevant in-app notices. Development drafts do not establish that a cloud setting or a new data flow is already live.

## Android permissions

Permissions must be checked against the actual build manifest and distribution channel. The current source does not declare broad Android13+ photo-library access or exact-alarm special access; camera, microphone, notification and file access are used according to the relevant feature. Do not copy permission lists from old releases into store declarations.

[Contributing](CONTRIBUTING.md) · [Code of Conduct](CODE_OF_CONDUCT.md) · [Release checks](releases/STORE_COMPLIANCE.md)
