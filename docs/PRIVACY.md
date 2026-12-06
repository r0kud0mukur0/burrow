# Burrow Mobile App Privacy Policy

**Effective date: 6 December 2026**

This policy applies to the free Burrow iOS and Android apps. The apps connect to a Burrow server that you choose. They do not include an app purchase or subscription; any server hosting or AI-provider charges are arranged separately by the server operator.

## Data collection by the app developer

The app developer does not operate a central collection service. The app has no advertising or analytics. Android includes Firebase Cloud Messaging for optional push notifications, as described below.

## Your chosen server

The app sends your chat content to the Burrow server URL that you enter. Optional notifications also connect to the platform's push service.

Your account details, conversations, messages, files, settings, and related app data are processed and stored by that server. The administrator controls that server's hosting, security, logs, backups, retention, and access to stored data. If you choose a developer-operated review demo, the app developer is also that server's operator. Contact the server administrator for information about those practices. Do not use a review demo for private or sensitive information.

The server may connect to the inference engine and optional services configured by its administrator to provide the app's features. The app itself sends your content only to your chosen server.

## AI models

To answer you, the server sends your messages, attached files and relevant memories to the AI models its administrator has set up. Some of those models may be run by other companies under their own privacy terms. The selected model, delegated work and configured fallback providers can affect who processes a request. Ask your server's administrator which providers it uses before sending sensitive information.

## Connected accounts

If you connect an account such as Linear or Notion, you sign in on that service's own page. The server keeps the resulting access in encrypted storage and uses it for authorized tasks, including automations you enable. The service receives requests and data needed for those tasks. Connection management is available through Burrow; some Android connection setup and management uses the web interface.

## Sign-in options

You can sign in with an email and password. iOS also offers Sign in with Apple or Google when your server supports them. With Sign in with Apple you can choose to hide your email address; the server then sees only Apple's relay address. Deleting your account also revokes the server's Sign in with Apple link when the server is set up to do so. The initial Android version uses password/invitation sign-in.

## Credentials

The iOS app stores credentials in Keychain. Android encrypts session and Cloudflare Access credentials using Android Keystore and excludes them from cloud backup and device transfer. Android does not persist your password. Protect access to your device.

## Notifications

When configured and enabled, iOS uses Apple Push Notification service and Android uses Google Firebase Cloud Messaging. Your chosen server stores a device token to deliver updates. Push providers process that token and delivery metadata. iOS notifications may contain task titles or summaries. Android pushes carry account, inbox and conversation identifiers and generic update text, not chat content. Turn notifications off in system settings; sign-out removes the app's local notification account association. Firebase analytics and automatic messaging initialization are disabled; Android registers push only after sign-in and notification permission.

## Account deletion

You can delete your account in the app's Settings. This deletes the account and its data on the server you selected. Contact that server's administrator with questions about server backups or administrative retention.

For independently operated servers, contact that server's administrator for deletion assistance. For a developer-operated demo, contact the app developer. The app developer does not have administrative access to independently operated servers simply because they use Burrow.

## Contact

To contact the app developer about this privacy policy, use the developer contact shown in the app's store listing. Do not include passwords, access keys or private chat content. Public bug reports can be opened on the Burrow GitHub repository.
