import CoreImage.CIFilterBuiltins
import HarnessKit
import SwiftUI
import UIKit

/// Settings → WhatsApp: link a number as a linked device (8-character code or
/// QR), verify your personal number, choose notifications, test, unlink.
struct WhatsAppView: View {
    @Environment(AppModel.self) private var app
    @State private var status: WhatsAppStatus?
    @State private var error: String?
    @State private var busy = false
    @State private var useQR = false
    @State private var linkPhone = ""
    @State private var newOwner = ""
    @State private var codes: [String: String] = [:]
    @State private var confirmUnlink = false
    @State private var notice: String?

    var body: some View {
        Form {
            Section {
                Text("Burrow joins your WhatsApp as a linked device, the same way WhatsApp Web does. It's free and not an official WhatsApp business integration: WhatsApp may restrict numbers that act like bots. The phone must stay registered and come online at least every 14 days or so.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if let s = status {
                if !s.available {
                    Section { Text("This server can't store WhatsApp sign-ins safely yet. Ask your admin to set a secrets key.").foregroundStyle(.red) }
                } else {
                    Section("Status") {
                        LabeledContent("WhatsApp", value: statusText(s))
                        if let e = s.lastError, !e.isEmpty, s.status != "connected" {
                            Text(e).font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    if s.status == "pairing" { pairingSection(s.pairing) }
                    else if !s.isLinked { linkSection }
                    if s.phoneAvailable == true {
                        Section {
                            NavigationLink { WhatsAppPhoneView() } label: { Label("Burrow phone", systemImage: "iphone") }
                        } footer: {
                            Text("No spare phone for the number? Burrow can run one for your account with the official WhatsApp app.")
                        }
                    }
                    if s.isLinked {
                        ownersSection(s)
                        settingsSection(s)
                        Section {
                            Button("Send a test message") { Task { await run { let n = try await $0.sendWhatsAppTest(); notice = "Sent to \(n) number\(n == 1 ? "" : "s")."; return nil } } }
                                .disabled(!s.hasVerifiedOwner)
                            Button("Unlink WhatsApp", role: .destructive) { confirmUnlink = true }
                        } footer: {
                            if let chat = s.currentChat { Text("Messages you send now go to “\(chat.title ?? "your current chat")”. Send /help on WhatsApp for commands.") }
                        }
                    }
                }
            } else if error == nil {
                HarnessProgressView(title: "Loading…")
            }
            if let notice { Section { Text(notice).foregroundStyle(.secondary) } }
            if let error { Section { Text(error).foregroundStyle(.red) } }
        }
        .navigationTitle("WhatsApp")
        .disabled(busy)
        .confirmationDialog("Unlink WhatsApp?", isPresented: $confirmUnlink, titleVisibility: .visible) {
            Button("Unlink", role: .destructive) { Task { await run { try await $0.unlinkWhatsApp() } } }
        } message: {
            Text("Burrow removes itself from your linked devices and forgets the sign-in. Your chats stay.")
        }
        .task(id: app.accountKey) { await load() }
        .task(id: status?.status == "pairing") {
            // While linking, check every 2 seconds until the phone confirms.
            while status?.status == "pairing", !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                if Task.isCancelled { break }
                await load()
            }
        }
    }

    private var linkSection: some View {
        Section {
            if useQR {
                Text("Burrow shows a QR code. On another device's screen is easiest: open this page on a computer, or scan from a second phone.")
                    .font(.footnote).foregroundStyle(.secondary)
                Button("Show QR code") { Task { await run { try await $0.linkWhatsApp() } } }
            } else {
                TextField("Number to link, with country code", text: $linkPhone)
                    .keyboardType(.phonePad)
                    .textContentType(.telephoneNumber)
                Button("Get a code") { Task { await run { try await $0.linkWhatsApp(phone: linkPhone.trimmingCharacters(in: .whitespaces)) } } }
                    .disabled(linkPhone.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            Button(useQR ? "Link with a phone number instead" : "Use a QR code instead") { useQR.toggle() }
        } header: {
            Text("Link a number")
        } footer: {
            Text(useQR
                 ? "On the phone: WhatsApp → Settings → Linked devices → Link a device, then scan."
                 : "Burrow shows an 8-character code. On the phone with that number: WhatsApp → Settings → Linked devices → Link a device → Link with phone number instead, and type it.")
        }
    }

    @ViewBuilder
    private func pairingSection(_ p: WhatsAppPairing?) -> some View {
        Section("Waiting for your phone") {
            if let code = p?.code {
                Text("On the phone with \(p?.phone ?? "that number"): WhatsApp → Settings → Linked devices → Link a device → Link with phone number instead, and enter:")
                    .font(.footnote)
                Text(code)
                    .font(.system(.largeTitle, design: .monospaced).weight(.semibold))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity)
                    .accessibilityLabel("Code \(code.map(String.init).joined(separator: " "))")
            } else if let qr = p?.qr, let image = Self.qrImage(qr) {
                Text("Scan with WhatsApp → Settings → Linked devices → Link a device.").font(.footnote)
                Image(uiImage: image)
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 260)
                    .padding(8)
                    .background(Color.white)
                    .frame(maxWidth: .infinity)
                    .accessibilityLabel("WhatsApp link QR code")
            } else {
                HarnessProgressView(title: "Starting…")
            }
            if let e = p?.error { Text(e).foregroundStyle(.red) }
            Button("Cancel", role: .cancel) { Task { await run { try await $0.unlinkWhatsApp() } } }
        }
    }

    private func ownersSection(_ s: WhatsAppStatus) -> some View {
        Section {
            ForEach(s.owners) { o in
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(o.number)
                        Spacer()
                        Text(o.verified ? "Verified" : "Waiting for code").font(.caption).foregroundStyle(o.verified ? .green : .secondary)
                    }
                    if !o.verified {
                        HStack {
                            TextField("6-digit code", text: Binding(get: { codes[o.id] ?? "" }, set: { codes[o.id] = $0 }))
                                .keyboardType(.numberPad)
                                .textContentType(.oneTimeCode)
                            Button("Verify") {
                                let code = codes[o.id] ?? ""
                                Task { await run { try await $0.verifyWhatsAppOwner(id: o.id, code: code) } }
                            }
                            .buttonStyle(.borderless)
                            .disabled((codes[o.id] ?? "").count < 6)
                        }
                        Button("Send the code again") { Task { await run { try await $0.resendWhatsAppCode(id: o.id); notice = "Sent a new code."; return nil } } }
                            .buttonStyle(.borderless).font(.footnote)
                    }
                }
                .swipeActions {
                    Button("Remove", role: .destructive) { Task { await run { try await $0.removeWhatsAppOwner(id: o.id); return try await $0.whatsAppStatus() } } }
                }
            }
            if s.owners.count < 3 {
                HStack {
                    TextField("Your number, with country code", text: $newOwner)
                        .keyboardType(.phonePad)
                        .textContentType(.telephoneNumber)
                    Button("Add") {
                        let number = newOwner.trimmingCharacters(in: .whitespaces)
                        Task {
                            await run {
                                try await $0.addWhatsAppOwner(number: number)
                                notice = "Sent a code on WhatsApp. Reply there with it, or type it here."
                                newOwner = ""
                                return try await $0.whatsAppStatus()
                            }
                        }
                    }
                    .buttonStyle(.borderless)
                    .disabled(newOwner.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        } header: {
            Text("Your number")
        } footer: {
            Text("Only numbers you verify can give Burrow instructions and get notifications. Messages from anyone else are ignored and never reach the assistant. Swipe to remove a number.")
        }
    }

    private func settingsSection(_ s: WhatsAppStatus) -> some View {
        Section {
            Toggle("Replies to your WhatsApp messages", isOn: Binding(
                get: { s.settings.replies },
                set: { v in Task { await run { try await $0.updateWhatsAppSettings(replies: v) } } }))
            Toggle("Notifications", isOn: Binding(
                get: { s.settings.notify },
                set: { v in Task { await run { try await $0.updateWhatsAppSettings(notify: v) } } }))
            ForEach(WhatsAppSettings.kindOrder, id: \.key) { kind in
                Toggle(kind.title, isOn: Binding(
                    get: { s.settings.kinds[kind.key] ?? true },
                    set: { v in Task { await run { try await $0.updateWhatsAppSettings(kinds: [kind.key: v]) } } }))
                    .padding(.leading, 12)
                    .disabled(!s.settings.notify)
            }
        } header: {
            Text("What Burrow sends")
        } footer: {
            Text("When you start a chat from WhatsApp, the answer comes back there too. Notifications are copies of the ones in your inbox.")
        }
    }

    private func statusText(_ s: WhatsAppStatus) -> String {
        switch s.status {
        case "connected": return "Linked to \(s.linkedNumber ?? "")"
        case "pairing": return "Waiting for your phone…"
        case "disconnected": return "Reconnecting"
        case "logged_out": return "Removed from WhatsApp; link again"
        default: return "Not linked"
        }
    }

    private func load() async {
        guard let client = app.client else { return }
        do { status = try await client.whatsAppStatus(); error = nil }
        catch { self.error = error.localizedDescription }
    }

    /// Runs one call; a returned status replaces the shown one.
    private func run(_ op: @escaping (HarnessClient) async throws -> WhatsAppStatus?) async {
        guard let client = app.client else { return }
        busy = true
        defer { busy = false }
        do {
            error = nil
            if let next = try await op(client) { status = next } else { status = try await client.whatsAppStatus() }
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// The QR drawn on the device from the text the server sent.
    static func qrImage(_ text: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "L"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)),
              let cg = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}
