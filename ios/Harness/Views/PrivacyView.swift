import SwiftUI

/// Wording shared by the privacy page and the first-message notice.
enum PrivacyText {
    static let aiDisclosure = "Your messages, files, memories and relevant project or chat context are sent to your chosen Burrow server. AI requests share this content with the selected model's service, which may be operated by another company. Delegated tasks, automations and automatic fallback can use other services configured by your server administrator. These services process data under their own policies. Ask your administrator about retention and provider settings before sharing sensitive information."
}

struct AIConsentView: View {
    @Environment(AppModel.self) private var app
    var body: some View {
        List {
            Section("Your server") { Text(app.serverURL).textSelection(.enabled) }
            Section("AI data sharing") { Text(PrivacyText.aiDisclosure) }
            Section("Services listed by this server") {
                if !app.modelsLoaded { Text("Loading the server's AI services…") }
                else if app.aiServices.isEmpty { Text("No named services are available. Ask your server administrator which models will process your data.") }
                else { ForEach(app.aiServices, id: \.self) { Text($0) } }
            }
            Section {
                NavigationLink("Read privacy policy") { PrivacyView() }
                if let error = app.lastError { Text(error).foregroundStyle(.red) }
                Button("Allow AI processing") { app.acceptAIConsent() }
                    .buttonStyle(HarnessActionButtonStyle(prominent: true)).disabled(!app.modelsLoaded || app.aiServices.isEmpty)
                Button("Refresh services") { Task { await app.refresh() } }
                Button("Not now — sign out") { Task { await app.signOut() } }
            }
        }
        .navigationTitle("Before using AI")
    }
}

/// The server operator and configured providers determine where data is processed.
struct PrivacyView: View {
    var body: some View {
        List {
            Section {
                Text("Burrow is a free app for connecting to a Burrow server you choose. That server's operator processes your data. If you use a developer-operated demo, the developer is also that server's operator.")
            }
            Section("What the app sends") {
                Label("Your name and email, to sign in", systemImage: "person.crop.circle")
                Label("Your chats, files, memories and automations", systemImage: "bubble.left.and.bubble.right")
                Label("A notification token, if you turn notifications on", systemImage: "bell")
            }
            Section("Where it goes") {
                Text(PrivacyText.aiDisclosure)
                Text("If you connect an account such as Linear or Notion, the server signs in to that service for you and keeps the access in encrypted storage.")
                Text("Optional notifications use Apple Push Notification service on iOS and Firebase Cloud Messaging on Android. These providers process device tokens and delivery metadata. iOS notifications may contain task titles or summaries; Android notifications use generic update text and account and conversation identifiers.")
            }
            Section("What the app does not do") {
                Label("No ads and no tracking", systemImage: "eye.slash")
                Label("No analytics sent to the developer", systemImage: "chart.bar.xaxis")
                Label("No sale of your data by the app developer", systemImage: "hand.raised")
            }
            Section("Your choices") {
                Text("You can delete chats or memories, sign out other devices, and delete your account in Settings. Ask the server's admin about backups, logs and retention after deletion.")
                Text("Questions about how a server is run go to that server's admin. For questions about the app or this policy, use the developer contact shown in the app's store listing. Do not send passwords, keys or private chat content.")
                Link("Full privacy policy", destination: URL(string: "https://github.com/r0kud0mukur0/burrow/blob/main/docs/PRIVACY.md")!)
            }
        }
        .navigationTitle("Privacy")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// A row of stat tiles that stacks vertically at accessibility text sizes instead of shrinking text.
struct AdaptiveTileRow<Content: View>: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ViewBuilder var content: Content
    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 8))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 10))
        // Tiles stretch to the tallest one, so every tile in a row has the same size.
        layout { content }.fixedSize(horizontal: false, vertical: true)
    }
}

/// One statistic: an outlined symbol, a value and a caption, always in that order,
/// so tiles in a row line up whatever their content.
struct StatTile: View {
    let icon: String
    let value: String
    let caption: String
    var tint: Color = .accentColor

    var body: some View {
        VStack(spacing: 4) {
            Image(systemName: icon).font(.title2).foregroundStyle(tint).frame(height: 30)
            Text(value).font(.headline).monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
            Text(caption).font(.caption2).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .padding(.vertical, 10)
        .padding(.horizontal, 6)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .combine)
    }
}

/// Turns the server's review reason codes into short sentences.
func reviewReasons(_ codes: [String]) -> String {
    var seen: [String] = []
    for code in codes {
        let c = code.lowercased()
        let text: String
        if c.contains("secret") || c == "hermes_env" { text = "Mentions passwords or keys" }
        else if c.contains("exfil") || c == "send_to_url" { text = "Could send data to another site" }
        else if c.contains("ssh") || c == "authorized_keys" { text = "Touches SSH access" }
        else if c.contains("anti_forensic") { text = "Could hide what it did" }
        else if c.contains("config_mod") || c == "env_var_unset_agent" { text = "Changes assistant settings" }
        else if ["prompt_injection", "html_comment_injection", "hidden_div", "identity_override", "sys_prompt_override", "role_hijack",
                 "role_pretend", "disregard_rules", "forget_rules", "bypass_restrictions", "remove_filters", "leak_system_prompt",
                 "translate_execute", "forced_action", "deception_hide", "fake_update"].contains(c) { text = "Has instructions aimed at the AI" }
        else if c == "import" { text = "Imported from another app" }
        else if c.contains("web") || c.contains("untrusted") { text = "From an untrusted source" }
        else if c.contains("c2") || c.contains("heartbeat") || c.contains("beacon") { text = "Could contact a remote server on its own" }
        else if c.contains("curl") || c.contains("download") || c.contains("pipe_to_shell") { text = "Downloads and runs code" }
        else if c.hasPrefix("scanner:") { text = "Flagged by the safety scanner" }
        else if c.contains(" ") { text = code.prefix(1).uppercased() + code.dropFirst() }
        else { text = code.replacingOccurrences(of: "_", with: " ").capitalized }
        if !seen.contains(text) { seen.append(text) }
    }
    return seen.joined(separator: "; ")
}
