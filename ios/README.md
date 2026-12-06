# Burrow for iOS

Native Swift/SwiftUI client for a Burrow server. The app, share extension, assets,
privacy manifest, and the `HarnessKit` package and tests are included here.
The earlier project name, Harness, remains in Xcode target and package names.

## Build and test

Use a Mac with Xcode and Swift 6. The app requires iOS 18 or newer; package tests
can run on macOS 15 or newer. No signing credentials are needed for simulator builds.

```sh
cd ios
swift test --package-path HarnessKit
xcodebuild -project Harness.xcodeproj -scheme Harness -configuration Debug \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath build/simulator \
  CODE_SIGNING_ALLOWED=NO build
```

Open `Harness.xcodeproj` to run on a simulator, then enter your Burrow server URL
and account. See [connecting clients](../docs/CONNECTING.md).

## Device signing and distribution

For your own distribution, replace `YOURTEAMID` with your Apple team/App ID prefix
and `com.example.harness` with your own unique bundle identifier throughout this
directory. Keep the app, `BurrowShare` extension and shared keychain group aligned,
including `HarnessKit/Sources/HarnessKit/ShareCredentials.swift`.

1. Select your team for both targets in Xcode's Signing & Capabilities. Enable
   Sign in with Apple and Push Notifications for the app and configure their
   corresponding Burrow server integrations.
2. Create the app and extension identifiers/profiles in your Apple account.
   Both targets must have access to the same shared keychain group.
3. Archive the Release configuration, then use Xcode Organizer to validate and
   distribute to App Store Connect. The checked-in `ExportOptions.plist` is a
   template for manual signing; replace its team, bundle IDs and profile names
   before using it.
4. Supply your own review account, screenshots, listing, privacy declarations,
   age-rating answers and support URL. A successful build is not store approval.

The owner's signing/bootstrap and upload scripts are intentionally not published.
Certificates, provisioning profiles, API private keys and keychain passwords are
not part of the source repository. Never commit them or Xcode user data.

## Versions and platform parity

The first public release is **1.0.0**. Versions use **major.feature.fix**: for
example, 1.1.0 adds features and 1.1.1 fixes defects. Set the same visible version
in all app/extension `MARKETING_VERSION` entries and Android's `versionName`.
Apple's internal `CURRENT_PROJECT_VERSION` and Android's `versionCode` must still
increase for uploads; these counters are separate from the visible release version.

Changes to shared mobile behavior should be implemented and tested on both iOS
and Android, or explicitly document the remaining platform gap in the PR.
