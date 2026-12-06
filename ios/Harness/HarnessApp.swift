import HarnessKit
import SwiftUI

@main
struct HarnessApp: App {
    @State private var remote = RemoteModel()
    @State private var connectionLifetime = LiveConnectionLifetime()
    @Environment(\.scenePhase) private var scenePhase
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    private var app: AppModel { delegate.app }

    var body: some Scene {
        WindowGroup {
            Group {
                if app.isSignedIn && app.needsPasswordChange {
                    NavigationStack { ChangePasswordView() }
                } else if app.isSignedIn {
                    Group {
                        if app.aiConsentAccepted { ConversationListView() }
                        else { NavigationStack { AIConsentView() } }
                    }
                        .id(app.accountKey)
                        .task { await app.refresh() }
                        .task(id: "\(connectionLifetime.enabled)|\(app.accountKey)|\(app.aiConsentAccepted)") {
                            guard connectionLifetime.enabled, app.aiConsentAccepted else { return }
                            await remote.run(app: app)
                        }
                } else {
                    NavigationStack { SignInView() }
                }
            }
            .environment(app)
            .environment(remote)
            .environment(connectionLifetime)
            .onChange(of: scenePhase, initial: true) { _, phase in
                connectionLifetime.update(phase, signedIn: app.isSignedIn)
            }
            .task { await app.observeNetwork() }
            .task(id: scenePhase) {
                if scenePhase == .active { await app.refreshConnectionRoute(force: true) }
            }
            .onChange(of: app.accountKey, initial: true) { _, key in
                connectionLifetime.update(scenePhase, signedIn: app.isSignedIn)
                remote.activate(key)
                app.syncShareCredentials()
            }
            .onReceive(NotificationCenter.default.publisher(for: .burrowDeviceShaken)) { _ in
                // Shake on any screen: screenshot it and open Send feedback.
                if app.isSignedIn && !app.needsPasswordChange && app.aiConsentAccepted { FeedbackCapture.present(app: app) }
            }
            .onOpenURL { url in
                if let id = ImportDeepLink.importId(from: url), app.isSignedIn && app.aiConsentAccepted { app.openImportId = id }
            }
            .sheet(item: Binding(get: { app.openImportId.map(ImportRoute.init) }, set: { app.openImportId = $0?.id })) { r in
                NavigationStack {
                    ImportDetailView(importId: r.id)
                        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { app.openImportId = nil } } }
                }
                .environment(app)
            }
        }
    }
}

/// Keep waiting states readable when the system asks us to reduce motion.
struct HarnessProgressView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let title: String

    var body: some View {
        Group {
            if reduceMotion {
                Label(title, systemImage: "hourglass")
            } else {
                ProgressView { Text(title) }
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
    }
}

enum HarnessShape {
    static let controlRadius: CGFloat = 8
    static let inset: CGFloat = 8
    static let cardRadius = controlRadius + inset
}

@MainActor enum HarnessHaptics {
    static func accepted() {
        guard UIApplication.shared.applicationState == .active else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }
    static func result(_ result: UINotificationFeedbackGenerator.FeedbackType) {
        guard UIApplication.shared.applicationState == .active else { return }
        UINotificationFeedbackGenerator().notificationOccurred(result)
    }
}

/// Shared form actions use compact text and a full 44pt target, at every Dynamic Type size.
struct HarnessActionButtonStyle: ButtonStyle {
    var prominent = false
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        let accent = configuration.role == .destructive ? Color.red : HarnessPalette.accent
        configuration.label
            .font(.subheadline.weight(.medium))
            .padding(.horizontal, 12).padding(.vertical, 6)
            .frame(minWidth: 44, minHeight: 44)
            .foregroundStyle(prominent ? HarnessPalette.onAccent : accent)
            .background(prominent ? accent : Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: HarnessShape.controlRadius))
            .contentShape(Rectangle())
            .opacity(!isEnabled ? 0.45 : configuration.isPressed ? 0.7 : 1)
    }
}

/// Quiet toolbar actions share a visual scale while keeping native touch targets.
struct HarnessQuietButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.callout)
            .foregroundStyle(.secondary)
            .frame(minWidth: 44, minHeight: 44)
            .background(configuration.isPressed ? Color.secondary.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: HarnessShape.controlRadius))
            .contentShape(Rectangle())
            .opacity(isEnabled ? 1 : 0.45)
    }
}

/// The app accent comes from the AccentColor asset (ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME), not a root
/// `.tint`, so system controls keep their roles: a root tint turned destructive swipe buttons butter or green.
/// Butter, deep green, and warm stone. System appearance and Dynamic Type remain native.
enum HarnessPalette {
    static let accent = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(red: 1, green: 239/255, blue: 179/255, alpha: 1) : UIColor(red: 1/255, green: 62/255, blue: 55/255, alpha: 1)
    })
    /// Text and icons drawn on the accent: white on deep green, deep green on butter.
    static let onAccent = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(red: 1/255, green: 62/255, blue: 55/255, alpha: 1) : .white
    })
    /// Deep green in both appearances, for filled buttons that always carry white text (swipe actions).
    static let green = Color(red: 1/255, green: 62/255, blue: 55/255)
    /// Soft fill for chips and badges: green tint in light mode, butter tint in dark.
    static let accentFill = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(red: 1, green: 239/255, blue: 179/255, alpha: 0.18) : UIColor(red: 1/255, green: 62/255, blue: 55/255, alpha: 0.12)
    })
    static let canvas = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(red: 32/255, green: 35/255, blue: 31/255, alpha: 1) : UIColor(red: 250/255, green: 248/255, blue: 242/255, alpha: 1)
    })
    static let sidebar = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(red: 25/255, green: 29/255, blue: 25/255, alpha: 1) : UIColor(red: 240/255, green: 237/255, blue: 229/255, alpha: 1)
    })
}

struct HarnessMark: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10).fill(Color(red: 1/255, green: 62/255, blue: 55/255))
            // A burrow entrance with a warm light inside.
            Path { p in
                p.move(to: CGPoint(x: 11, y: 26)); p.addLine(to: CGPoint(x: 11, y: 15))
                p.addArc(center: CGPoint(x: 17, y: 15), radius: 6, startAngle: .degrees(180), endAngle: .degrees(0), clockwise: false)
                p.addLine(to: CGPoint(x: 23, y: 26))
            }.stroke(Color(red: 1, green: 239/255, blue: 179/255), style: StrokeStyle(lineWidth: 2.8, lineCap: .round))
            Circle().fill(Color(red: 1, green: 239/255, blue: 179/255)).frame(width: 3, height: 3).offset(y: 6)
        }.frame(width: 34, height: 34).accessibilityLabel("Burrow")
    }
}
