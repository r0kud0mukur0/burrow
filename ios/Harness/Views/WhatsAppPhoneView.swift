import HarnessKit
import SwiftUI
import UIKit

/// Settings → WhatsApp → Burrow phone: an Android phone Burrow runs for this
/// account with the official WhatsApp app. Register the dedicated number on
/// its screen here (tap the picture, type, use the keys), entering the SMS
/// code yourself, then link Burrow to that number.
struct WhatsAppPhoneView: View {
    @Environment(AppModel.self) private var app
    @State private var info: WhatsAppPhoneInfo?
    @State private var screen: UIImage?
    @State private var typing = ""
    @State private var pairingCode: String?
    @State private var busy = false
    @State private var error: String?
    @State private var confirmDelete = false

    private var phone: WhatsAppPhone? { info?.phone }

    var body: some View {
        Form {
            if let info {
                if !info.available {
                    Section { Text("This server doesn’t run Burrow phones.").foregroundStyle(.secondary) }
                } else if let p = phone {
                    if let code = pairingCode {
                        Section("Code to type on the phone") {
                            Text(code).font(.system(.title, design: .monospaced).weight(.semibold)).frame(maxWidth: .infinity).textSelection(.enabled)
                            Text("On the phone: ⋮ → Linked devices → Link a device → Link with phone number instead, and type this code.").font(.footnote)
                        }
                    }
                    Section { Text(line(p)).font(.footnote).foregroundStyle(.secondary) }
                    if p.isReady { screenSection(p); controlsSection(p); stepsSection }
                    Section {
                        if !p.isAwake || p.error != nil {
                            Button(p.error != nil ? "Try again" : "Wake phone") { Task { await act { _ = try await $0.setUpWhatsAppPhone() } } }
                        } else {
                            Button("Put to sleep") { Task { await act { try await $0.sleepWhatsAppPhone() } } }
                        }
                        Button("Delete phone", role: .destructive) { confirmDelete = true }
                    }
                } else {
                    Section {
                        Text("No spare phone for the number? Burrow can run an Android phone for your account with the official WhatsApp app. You register your dedicated number on it here, and Burrow links to it. It sleeps when you’re not using it.")
                            .font(.footnote)
                        Button("Set up a phone") { Task { await act { _ = try await $0.setUpWhatsAppPhone() } } }
                    }
                }
            } else if error == nil {
                HarnessProgressView(title: "Loading…")
            }
            if let error { Section { Text(error).foregroundStyle(.red) } }
        }
        .navigationTitle("Burrow phone")
        .navigationBarTitleDisplayMode(.inline)
        .disabled(busy)
        .confirmationDialog("Delete this phone?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { Task { await act { try await $0.deleteWhatsAppPhone() } } }
        } message: {
            Text("The phone and the WhatsApp registration on it are deleted. If Burrow is linked to that number it stops working until you link it again.")
        }
        .task(id: app.accountKey) {
            // Refresh the screen every second while it's usable, the status every few seconds.
            var tick = 0
            while !Task.isCancelled {
                if tick % 3 == 0 || !(phone?.isReady ?? false) { await load() }
                if phone?.isReady == true { await refreshScreen() }
                tick += 1
                try? await Task.sleep(for: .seconds(phone?.isReady == true ? 1 : 3))
            }
        }
    }

    private func line(_ p: WhatsAppPhone) -> String {
        if let e = p.error { return "The phone had a problem: \(e)" }
        if !p.isAwake { return "Asleep. Burrow wakes it about once a week so WhatsApp keeps working." }
        if !p.booted || p.preparing { return "Starting the phone and installing WhatsApp. This takes a minute or two." }
        if !p.whatsappInstalled { return "WhatsApp isn’t installed yet." }
        return "Awake. Tap the screen below to use the phone."
    }

    private func screenSection(_ p: WhatsAppPhone) -> some View {
        Section {
            if let screen {
                Image(uiImage: screen)
                    .resizable()
                    .scaledToFit()
                    .frame(maxHeight: 520)
                    .frame(maxWidth: .infinity)
                    .overlay {
                        GeometryReader { geo in
                            Color.clear.contentShape(Rectangle())
                                .gesture(SpatialTapGesture().onEnded { tap in
                                    guard let w = p.width, let h = p.height, geo.size.width > 0, geo.size.height > 0 else { return }
                                    let x = min(max(Int(tap.location.x / geo.size.width * CGFloat(w)), 0), w - 1)
                                    let y = min(max(Int(tap.location.y / geo.size.height * CGFloat(h)), 0), h - 1)
                                    Task { await send(.tap(x: x, y: y)) }
                                })
                        }
                    }
                    .accessibilityLabel("The phone’s screen")
                    .accessibilityHint("Tap to tap the phone at that spot")
            } else {
                HarnessProgressView(title: "Loading the screen…")
            }
        }
    }

    private func controlsSection(_ p: WhatsAppPhone) -> some View {
        Section {
            HStack {
                TextField("Type on the phone", text: $typing)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .onSubmit { typeIt() }
                Button("Type") { typeIt() }.disabled(typing.isEmpty)
            }
            HStack {
                Button("Back") { Task { await send(.key("back")) } }
                Spacer()
                Button("Home") { Task { await send(.key("home")) } }
                Spacer()
                Button("Enter") { Task { await send(.key("enter")) } }
                Spacer()
                Button("Delete") { Task { await send(.key("delete")) } }
            }
            .buttonStyle(.borderless)
            HStack {
                Button("Scroll down") { Task { await scroll(p, down: true) } }
                Spacer()
                Button("Scroll up") { Task { await scroll(p, down: false) } }
            }
            .buttonStyle(.borderless)
        } footer: {
            Text("Letters, numbers, spaces and + - . @ _ , : / can be typed from here; use the phone’s keyboard on screen for anything else.")
        }
    }

    private var stepsSection: some View {
        Section("Steps") {
            Text("1. Tap OK on WhatsApp’s notice, then Agree and continue.")
            Text("2. Enter your dedicated number and tap Next. Type the SMS code WhatsApp sends to that number yourself.")
            Text("3. Finish WhatsApp’s setup (your name; you can skip backups).")
            Text("4. Go back to WhatsApp settings, choose Link with a phone number, enter the same number and get a code. The code appears at the top of this screen; type it on the phone under ⋮ → Linked devices → Link a device → Link with phone number instead.")
        }
        .font(.footnote)
    }

    private func typeIt() {
        let t = typing
        guard !t.isEmpty else { return }
        typing = ""
        Task { await send(.text(t)) }
    }

    private func scroll(_ p: WhatsAppPhone, down: Bool) async {
        guard let w = p.width, let h = p.height else { return }
        let x = w / 2, a = h * 7 / 10, b = h * 3 / 10
        await send(down ? .swipe(x1: x, y1: a, x2: x, y2: b) : .swipe(x1: x, y1: b, x2: x, y2: a))
    }

    private func load() async {
        guard let client = app.client else { return }
        do {
            info = try await client.whatsAppPhone()
            let s = try? await client.whatsAppStatus()
            pairingCode = s?.status == "pairing" ? s?.pairing?.code : nil
            error = nil
        } catch { self.error = error.localizedDescription }
    }

    private func refreshScreen() async {
        guard let client = app.client, let data = try? await client.whatsAppPhoneScreen(), let image = UIImage(data: data) else { return }
        screen = image
    }

    private func send(_ input: WhatsAppPhoneInput) async {
        guard let client = app.client else { return }
        do {
            try await client.whatsAppPhoneInput(input)
            try? await Task.sleep(for: .milliseconds(400))
            await refreshScreen()
        } catch { self.error = error.localizedDescription }
    }

    private func act(_ work: (HarnessClient) async throws -> Void) async {
        guard let client = app.client else { return }
        busy = true; defer { busy = false }
        do { try await work(client); await load() } catch { self.error = error.localizedDescription }
    }
}
