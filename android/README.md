# Burrow for Android

Native Kotlin and Jetpack Compose client for the existing Burrow server. Android 9 (API 28) or later. It uses the same accounts, projects, chat models, approval policies and saved runs as web and iOS. It does not host an AI model or require a second backend.

## First internal-test build

Implemented: password/invitation sign-in, encrypted session storage, project/chat lists and running indicators, streamed replies and thinking, reconnect/replay, model selection, Build/Plan, per-chat Manual/Auto respecting administrator enforcement, questions and approvals, message queues with Send now/remove, file attachments, Markdown/code/tables, collapsed sources, copy/edit/regenerate, inbox, project instructions and map summaries, schedules, memory, knowledge collections, skills, custom roles, cloud connections, saved secrets, sessions and account deletion.

This is an initial native client, not complete iOS feature parity. Google OAuth, WhatsApp QR setup, GitHub account setup, interactive workspace terminals/browser, full map editing, sharing controls and advanced administration still use the web app. Native Android push needs Firebase configuration. These gaps should be completed and tested before describing the app as having full platform parity.

## Build and verify

Install JDK 17 and Android SDK 36. Set `JAVA_HOME` and `ANDROID_HOME` (or use ignored `local.properties`). From this directory:

```sh
./gradlew :app:testDebugUnitTest :app:lintDebug :app:assembleDebug
# Start an Android emulator; select it explicitly if a phone is also connected.
ANDROID_SERIAL=emulator-5554 ./gradlew :app:connectedDebugAndroidTest
```

On Windows use `gradlew.bat` and PowerShell environment variables. Tests use a local fixture server and synthetic accounts; they do not contact a production model or change production data. The instrumented flow verifies login, model retention, streaming, queuing and answering a question. Network tests cover credential-safe redirects, SSE parsing, replay, cancellation and send idempotency.

The app defaults to HTTPS and refuses redirects with session/Cloudflare credentials. HTTP requires an explicit opt-in and a private/local server address. Android Keystore encrypts session and Access credentials. Passwords are not persisted; backups and device transfers are disabled. Signing files, Firebase configuration and build output are ignored by Git.

## Release signing

Create a private upload key with Android Studio or `keytool`, then create ignored `android/keystore.properties`:

```properties
storeFile=/absolute/private/path/upload.jks
storePassword=YOUR_PRIVATE_PASSWORD
keyAlias=upload
keyPassword=YOUR_PRIVATE_PASSWORD
```

Keep the key and passwords in a backed-up private location, outside this repository. Do not send them in chat or commit them. Then:

```sh
./gradlew :app:lintRelease :app:assembleRelease :app:bundleRelease
```

Outputs: `app/build/outputs/apk/release/app-release.apk` for direct installation, and `app/build/outputs/bundle/release/app-release.aab` for Google Play. The release application ID is `com.shinymewtwo.harness`; debug adds `.debug`. Increase `versionCode` before each new Play upload. Choose your permanent application ID before the first upload if distributing a fork.

## Google Play internal testing

The account owner must create a [Play Console developer account](https://play.google.com/console/signup), finish the requested verification and accept the terms before publishing.

Create the Burrow app, configure Play App Signing, then open **Test and release → Testing → Internal testing**. Upload the signed AAB, add testers and publish the internal test. Share its opt-in link with those testers. Follow the current [Google internal testing instructions](https://support.google.com/googleplay/android-developer/answer/9845334) and any Console requirements. Provide reviewers/testers with a non-admin test account on a reachable server. Verify the privacy-policy URL and declarations before a wider release; internal testing does not imply production approval.

## Firebase push (optional)

The app works without Firebase configuration; Inbox remains available while signed in. Background task execution stays on the Burrow server. The Android process can be suspended or killed; on return the app resumes a saved stream instead of submitting a second task. It does not promise a permanent background socket.

1. Create a Firebase project and register an Android app with the release application ID. Download `google-services.json` into `android/app/`. Add the `.debug` application as a second Firebase client if building debug with push. See [Firebase Android setup](https://firebase.google.com/docs/android/setup).
2. Enable the FCM HTTP v1 API. Give a dedicated server service account only the permissions needed to send messages. Store its JSON key on the server, never in the APK or source repository. See [FCM HTTP v1](https://firebase.google.com/docs/cloud-messaging/send/v1-api).
3. Deploy the server code and migration `0329_android_push.sql`. Mount the service-account file read-only into the Burrow container and set `HARNESS_FCM_SERVICE_ACCOUNT_FILE` to its container path. Set `HARNESS_FCM_PACKAGE` to the release application ID. An unset variable leaves Android push disabled; Apple push remains independent.
4. Rebuild the app with its Firebase client configuration, install it and choose **Settings → Enable notifications**. On Android 13+ grant the system permission. FCM requires compatible Google Play services.
5. Verify an approval and a failed-chat alert while the app is in the background. Check tapping routes to the correct chat, signing out suppresses notifications, and switching accounts does not deliver the previous account's alerts. Push payloads contain identifiers and generic update text, not conversation content.

The server tests verify case-sensitive Android tokens, validation and account isolation; they do not prove Google delivery. `LivePushTest` is an opt-in check for a signed-out disposable emulator with Firebase configured and notification permission granted. It is skipped by ordinary test runs. Run it with instrumentation argument `livePush=true`; it writes a temporary private `files/live-push-ready.json` containing the device token, then waits up to 90 seconds for a real data-only FCM message. Send `owner_id` from that file, `conversation_id=test-chat`, and `inbox_id=test-delivery` to that token. The test checks notification display, route parsing, wrong-account suppression and sign-out suppression, then removes its temporary session and token file. It does not verify a physical tap or replace testing the server's full approval/failure delivery flow. Never put a server key in the test APK.

## Release checks

`PhysicalReleaseTest` is an opt-in test against a real server on an unlocked
Android device. Use a signed-out debug installation with Firebase configured and
notification permission granted. Create a disposable, non-admin account whose
email starts with `release-device-test-`, and create an empty chat for that account.
This test permanently deletes that account and its data; never use a real account.

Place a private `files/physical-release.json` in the debug app's sandbox with
`disposable: true`, `server` (HTTPS URL), `email`, `password`, `owner` (user ID),
`conversation` (chat ID), and `title` (chat title). Run the instrumentation class
`com.shinymewtwo.harness.PhysicalReleaseTest` with `physicalRelease=true`. It writes
`files/physical-release-ready.json` after login and push registration. A separate
trusted sender must send a data-only FCM message to its `token`, with `owner_id`
and `conversation_id` from the file and a unique `inbox_id`, within 90 seconds.
Keep sender credentials outside the app and repository.

The test dispatches the received notification's actual Android PendingIntent and
checks the matching chat is displayed. It then checks cancel preserves the
account, confirms deletion through the native UI, and checks the saved session is
rejected. It also clears its local test state and temporary files. The external
test runner must delete the disposable server account if the test fails before
deletion, and verify any setup session is revoked after success. This checks the
notification action, not a human tap in the system notification shade.

Verified on a Samsung SM-A075F running Android 16 on 2026-12-06 with a real server
and FCM delivery. This does not replace testing an optimized Play-installed build.

- Run unit, emulator and lint checks; install the optimized release APK and verify startup.
- Exercise a real server with a test account: login, messages, attachments, reconnect, cancellation, approval enforcement and sign-out.
- Check both themes, large text, TalkBack, keyboard dismissal and a physical Android device.
- Configure and test push before advertising background alerts.
- Verify the signed AAB in Play internal testing and inspect its pre-launch report before wider distribution.
