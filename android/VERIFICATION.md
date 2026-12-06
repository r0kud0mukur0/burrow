# Android internal-test candidate — 6 December 2026

Version 0.1.0 (1), Android 9+, target SDK 36. Release APK and AAB are upload-key signed. Firebase is not configured in this candidate.

Passed:

- Six JVM tests: HTTPS/private-LAN validation, SSE parsing, credential-safe redirects, saved-sequence replay without re-sending, stream cancellation and send idempotency/model retention.
- One instrumented end-to-end workflow on an Android 14 emulator: password sign-in, selected Gemini model retention, streamed activity, queued message and question answer. Checked in light theme and dark theme with 1.3× system text; final inline-question fix verified at the larger size.
- Android release lint: no errors. Remaining warnings concern newer dependency versions/target SDK, launcher shape and optional Kotlin extension style.
- Optimized release APK cold launch in the emulator: sign-in screen displayed, no AndroidRuntime crash.
- APK signature verification, Google bundletool validation, ZIP alignment and 16 KB ELF load alignment for packaged arm64/x86_64 libraries.
- Three Rust tests with a disposable PostgreSQL database and a non-BYPASSRLS role: Android token case/account isolation, FCM token bounds, and existing iOS token transfer behavior. The new migration ran successfully. No production database was used.
- Nineteen public-export tests; a committed-source export passed the private-identifier scan. Signing keys, passwords and Firebase files are excluded.

Not verified or released:

- No Google Play developer account or Firebase project exists yet. No Play upload or live FCM delivery occurred. The server-side FCM change has not been deployed to production.
- No physical-device functional test, TalkBack audit, Google Play pre-launch report or end-to-end live-server run was completed. Brief accidental debug/test installation on the connected phone was reversed; subsequent tests targeted the emulator explicitly.
- This candidate does not yet provide full iOS/web parity; see README for the remaining native screens. It must not be described as production-ready or as having working background push until those release checks are completed.

The build tool requires a real upload signing key for a signed release. Keep its private backup separately; never include it in the source export or Play listing assets.
