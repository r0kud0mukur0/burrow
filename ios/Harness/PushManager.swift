import HarnessKit
import UIKit
import UserNotifications

/// Owns the app model so APNs callbacks (which arrive on the app delegate) can reach it.
@MainActor
final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    let app = AppModel()

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        let hex = deviceToken.map { String(format: "%02x", $0) }.joined()
        Task { await app.pushTokenReceived(hex) }
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        app.pushStatus = "Could not register: \(error.localizedDescription)"
    }

    /// Show job results as banners even while the app is open.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification)
        async -> UNNotificationPresentationOptions {
        await app.refreshUnread()
        return [.banner, .list, .sound, .badge]
    }

    /// Tapping a notification opens the conversation the job ran in.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        let conversation = info["conversation_id"] as? String
        let inbox = info["inbox_id"] as? String
        let importId = info["import_id"] as? String
        await app.openFromNotification(conversation: conversation, inboxId: inbox, importId: importId)
    }
}

/// The APNs environment this build's entitlement points at.
enum PushEnvironment {
    #if DEBUG
    static let name = "sandbox"
    #else
    static let name = "production"
    #endif
}

extension AppModel {
    /// Register with APNs only if the person already allowed notifications. Never prompts.
    func enablePush() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral: UIApplication.shared.registerForRemoteNotifications()
        default: break
        }
    }

    /// Ask for permission, from a button the person tapped, then register.
    func requestPush() async {
        do {
            let granted = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .badge, .sound])
            guard granted else { pushStatus = "Notifications are off for Burrow in iOS Settings."; return }
            pushStatus = nil
            UIApplication.shared.registerForRemoteNotifications()
        } catch {
            pushStatus = error.localizedDescription
        }
    }

    func pushTokenReceived(_ hex: String) async {
        pushToken = hex
        guard let client else { return }
        do {
            try await client.registerDevice(token: hex, environment: PushEnvironment.name,
                                            bundleId: Bundle.main.bundleIdentifier ?? "com.example.harness",
                                            label: UIDevice.current.name)
            guard self.client?.credentials == client.credentials else { return }
            pushStatus = nil
        } catch {
            guard self.client?.credentials == client.credentials else { return }
            pushStatus = "Could not register with the server: \(error.localizedDescription)"
        }
    }

    func openFromNotification(conversation: String?, inboxId: String?, importId: String? = nil) async {
        if let conversation { pendingConversation = conversation }
        else if let importId { await openImport(importId) }
        else { showInbox = true }
        if let inboxId, let client { _ = try? await client.markInbox(inboxId, read: true) }
        await refreshUnread()
    }

    /// Show one import over everything else, after any open inbox sheet has gone.
    func openImport(_ id: String) async {
        if showInbox {
            showInbox = false
            try? await Task.sleep(for: .milliseconds(450))
        }
        openImportId = id
    }

    func refreshUnread() async {
        guard let client else { return }
        if let page = try? await client.inbox(unreadOnly: true, limit: 1),
           self.client?.credentials == client.credentials { setUnread(page.unreadCount) }
    }

    func setUnread(_ n: Int) {
        unreadCount = n
        UNUserNotificationCenter.current().setBadgeCount(n)
    }
}
