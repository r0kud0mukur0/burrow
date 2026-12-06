import Observation
import SwiftUI
import UIKit

/// Keep brief app switches connected, then release the observers before suspension.
@MainActor @Observable
final class LiveConnectionLifetime {
    private(set) var enabled = true
    private var backgroundTask = UIBackgroundTaskIdentifier.invalid
    private var expiry: Task<Void, Never>?

    func update(_ phase: ScenePhase, signedIn: Bool) {
        guard signedIn else { finish(); enabled = false; return }
        switch phase {
        case .active:
            finish()
            enabled = true
        case .inactive:
            // Acquire the assertion before entering the background. Inactive also
            // covers Control Center and system prompts; neither closes live sync.
            guard enabled, backgroundTask == .invalid else { return }
            backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Chat connection") { [weak self] in
                Task { @MainActor in self?.suspend() }
            }
        case .background:
            guard expiry == nil else { return }
            expiry = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(20)) } catch { return }
                self?.suspend()
            }
        @unknown default: break
        }
    }

    private func suspend() {
        enabled = false
        finish()
    }

    private func finish() {
        expiry?.cancel()
        expiry = nil
        if backgroundTask != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundTask)
            backgroundTask = .invalid
        }
    }
}
