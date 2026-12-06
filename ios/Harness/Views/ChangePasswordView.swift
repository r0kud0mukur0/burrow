import SwiftUI

/// Shown after signing in with a temporary password from an admin.
struct ChangePasswordView: View {
    @Environment(AppModel.self) private var app
    @State private var current = ""
    @State private var new = ""
    @State private var again = ""
    @State private var busy = false
    @State private var problem: String?

    var body: some View {
        Form {
            Section {
                SecureField("Temporary password", text: $current)
                    .textContentType(.password)
                SecureField("New password", text: $new)
                    .textContentType(.newPassword)
                SecureField("New password again", text: $again)
                    .textContentType(.newPassword)
            } footer: {
                Text("Your admin gave you a temporary password. Choose your own, at least 10 characters.")
            }
            if let problem {
                Section { Text(problem).foregroundStyle(.red) }
            }
            Section {
                Button {
                    Task { await save() }
                } label: {
                    HStack {
                        Text("Set password")
                        if busy { Spacer(); ProgressView() }
                    }
                }
                .disabled(busy || current.isEmpty || new.isEmpty || again.isEmpty)
            }
            Section {
                Button("Sign out", role: .destructive) { Task { await app.signOut() } }
            }
        }
        .navigationTitle("Set a new password")
    }

    private func save() async {
        problem = nil
        guard new.count >= 10 else { problem = "The new password needs at least 10 characters."; return }
        guard new == again else { problem = "The new passwords do not match."; return }
        busy = true
        defer { busy = false }
        if !(await app.changePassword(current: current, new: new)) {
            problem = app.lastError ?? "Could not change the password."
        }
    }
}
