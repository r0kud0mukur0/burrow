# Burrow Mobile App Privacy Policy

**Effective date: 6 December 2026**

This policy applies to the Burrow iOS and Android apps.

## Data collection by the app developer

The app developer does not operate a central collection service. The app has no advertising or analytics. Android includes Firebase Cloud Messaging for optional push notifications, as described below.

## Your chosen server

The app sends your chat content to the Burrow server URL that you enter. Optional notifications also connect to the platform's push service.

Your account details, conversations, messages, files, settings, and related app data are processed and stored by that server. The server is operated by its administrator, not by the app developer. The administrator controls that server's hosting, security, logs, backups, retention, and access to stored data. Contact the server administrator for information about those practices.

The server may connect to the inference engine and optional services configured by its administrator to provide the app's features. The app itself sends your content only to your chosen server.

## AI models

To answer you, the server sends your messages, attached files and relevant memories to the AI models its administrator has set up. Some of those models may be run by other companies under their own privacy terms. The app tells you this before your first message. Ask your server's administrator which models it uses.

## Connected accounts

If you connect an account such as Linear or Notion, you sign in on that service's own page. The server keeps the resulting access in encrypted storage and uses it only when you ask the assistant to use that service. You can disconnect at any time in the app.

## Sign-in options

You can sign in with an email and password. iOS also offers Sign in with Apple or Google when your server supports them. With Sign in with Apple you can choose to hide your email address; the server then sees only Apple's relay address. Deleting your account also revokes the server's Sign in with Apple link when the server is set up to do so. The initial Android version uses password/invitation sign-in.

## Credentials

The iOS app stores credentials in Keychain. Android encrypts session and Cloudflare Access credentials using Android Keystore and excludes them from cloud backup and device transfer. Android does not persist your password. Protect access to your device.

## Notifications

When configured and enabled, iOS uses Apple Push Notification service and Android uses Google Firebase Cloud Messaging. Your chosen server stores a device token to deliver updates. Push providers process that token and delivery metadata. Android pushes carry account, inbox and conversation identifiers and generic update text, not chat content. Turn notifications off in system settings; sign-out removes the app's local notification account association. Firebase analytics and automatic messaging initialization are disabled; Android registers push only after sign-in and notification permission.

## Account deletion

You can delete your account in the app's Settings. This deletes the account and its data on the server you selected. Contact that server's administrator with questions about server backups or administrative retention.

The app developer cannot delete server data on your behalf because the developer does not operate your chosen server or collect its data.

## Contact

To contact the app developer about this privacy policy, open an issue on the Burrow GitHub repository.
