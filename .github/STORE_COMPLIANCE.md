# Store Compliance

Last updated: 2026-11-12

This document tracks the release checks required before submitting InkPaper to app stores. It is written for maintainers and store-review preparation. The project ships Android only, so Google Play is the only store channel.

## Google Play

Google Play requires apps with account creation to provide an in-app path for deleting app accounts and associated data, and a web link where users can request account and associated data deletion. The web link must work, be relevant, reference the app or developer name, and make the deletion pathway easy to discover. Source: [Google Play Console Help](https://support.google.com/googleplay/android-developer/answer/13327111).

Current app-side status:

- The app has no account system: notes live in the local database and the app never registers or signs in to a note server. There is therefore no in-app account to delete, and no in-app account-deletion screen.
- Access to a Memos server is limited to "Import from Memos", which the user starts explicitly with their own server address and access token; the token is used only inside that import session and is not stored afterwards.
- Public deletion URL is `https://inkpaper.cn/account-deletion.html` (covers the removed account system and any data a user may have stored on our services).
- Android manifest does not request broad photo/video access or exact-alarm special access. User-created reminders fall back to normal system alarms when exact scheduling is unavailable.

Before Google Play submission:

- Confirm the Data safety form discloses user content, photos/files, the optional Memos import (one-off read-only access to a server the user enters), optional AI and WebDAV transfer, feedback, crash diagnostics, and Android analytics only when actually enabled.
- In the account deletion answers, state that the app has no account system and provide `https://inkpaper.cn/account-deletion.html` for users who created data on our services.
- Reminders use normal system alarm fallback on Android 12+ when exact scheduling is unavailable; do not request exact-alarm special access unless the product is changed to a policy-eligible alarm/calendar use case.
- Build the signed AAB with the production keystore and verify upload signing configuration before rollout.

## Release Verification

Run locally or in CI before tagging:

```bash
dart tool/inkpaper.dart store-check
dart tool/inkpaper.dart verify
dart tool/inkpaper.dart build android-release
dart tool/inkpaper.dart build android-aab
```

Platform notes:

- Android builds require Android SDK, JDK 17, and release signing secrets. Google
  Play submission should use the signed AAB from
  `dart tool/inkpaper.dart build android-aab`.
- The repository has no other platform targets.
