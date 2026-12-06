import HarnessKit
import SwiftUI

/// Admin → Users: the main way to add people.
struct AdminUsersView: View {
    @Environment(AppModel.self) private var app
    @State private var users: [AdminUser] = []
    @State private var search = ""
    @State private var adding = false
    @State private var revealed: RevealedPassword?

    var body: some View {
        List {
            ForEach(users) { u in
                NavigationLink {
                    AdminUserDetailView(user: u, onChanged: { Task { await load() } }, onPassword: { revealed = $0 })
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(u.name).lineLimit(1)
                            if u.isAdmin { Text("admin").font(.caption2).padding(.horizontal, 5).background(.tint.opacity(0.15), in: Capsule()) }
                        }
                        Text(u.email).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        Text("\(u.status) · last sign-in \(adminShortDate(u.lastLoginAt)) · \(u.messages30d ?? 0) msgs/30d")
                            .font(.caption2)
                            .foregroundStyle(u.disabled ? .red : .secondary)
                    }
                }
            }
        }
        .overlay {
            if users.isEmpty { ContentUnavailableView.search(text: search) }
        }
        .navigationTitle("Users")
        .searchable(text: $search, prompt: "Name or email")
        .task(id: search) { await load() }
        .refreshable { await load() }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { adding = true } label: { Image(systemName: "person.badge.plus") }
                    .accessibilityLabel("Add user")
            }
        }
        .sheet(isPresented: $adding) {
            NavigationStack {
                AddUserView { password in
                    Task { await load() }
                    if let password { revealed = password }
                }
            }
        }
        .sheet(item: $revealed) { r in NavigationStack { PasswordOnceView(revealed: r) } }
    }

    private func load() async {
        guard let c = app.client else { return }
        do { users = try await c.adminUsers(search: search) } catch { app.report(error, from: c) }
    }
}

struct RevealedPassword: Identifiable {
    let email: String
    let password: String
    var id: String { email + password }
}

func adminShortDate(_ iso: String?) -> String {
    guard let iso, iso.count >= 10 else { return "never" }
    return String(iso.prefix(10))
}

/// A generated password, shown exactly once.
struct PasswordOnceView: View {
    @Environment(\.dismiss) private var dismiss
    let revealed: RevealedPassword
    @State private var copied = false

    var body: some View {
        Form {
            Section {
                Text(revealed.password).font(.title3.monospaced()).textSelection(.enabled)
                Button(copied ? "Copied" : "Copy", systemImage: "doc.on.doc") {
                    UIPasteboard.general.string = revealed.password
                    copied = true
                }
            } header: {
                Text(revealed.email)
            } footer: {
                Text("Shown once. Give it to the user privately. They choose their own at the next sign-in unless you turned that off.")
            }
        }
        .navigationTitle("Temporary password")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
    }
}

/// Generate-or-type password controls shared by add and reset.
struct PasswordChoice: View {
    @Binding var generate: Bool
    @Binding var password: String
    @Binding var mustChange: Bool

    var body: some View {
        Toggle("Generate a password", isOn: $generate)
        if !generate {
            SecureField("Password (at least 10 characters)", text: $password)
                .textContentType(.newPassword)
        }
        Toggle("Must change at next sign-in", isOn: $mustChange)
    }

    var valid: Bool { generate || password.count >= 10 }
}

struct AddUserView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let onCreated: (RevealedPassword?) -> Void
    @State private var email = ""
    @State private var name = ""
    @State private var role = "user"
    @State private var generate = true
    @State private var password = ""
    @State private var mustChange = true
    @State private var busy = false

    var body: some View {
        Form {
            Section {
                TextField("Email", text: $email)
                    .keyboardType(.emailAddress)
                    .textContentType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                TextField("Name", text: $name)
                Picker("Role", selection: $role) {
                    Text("User").tag("user")
                    Text("Admin").tag("admin")
                }
            }
            Section("Password") {
                PasswordChoice(generate: $generate, password: $password, mustChange: $mustChange)
            }
        }
        .navigationTitle("Add user")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Create") { Task { await create() } }
                    .disabled(busy || !email.contains("@") || name.trimmingCharacters(in: .whitespaces).isEmpty
                              || !(generate || password.count >= 10))
            }
        }
    }

    private func create() async {
        guard let c = app.client else { return }
        busy = true
        defer { busy = false }
        do {
            let (u, generated) = try await c.adminCreateUser(email: email, name: name, role: role,
                                                            password: generate ? nil : password, mustChange: mustChange)
            dismiss()
            onCreated(generated.map { RevealedPassword(email: u.email, password: $0) })
        } catch { app.report(error, from: c) }
    }
}

struct AdminUserDetailView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State var user: AdminUser
    let onChanged: () -> Void
    let onPassword: (RevealedPassword) -> Void
    @State private var name = ""
    @State private var email = ""
    @State private var role = "user"
    @State private var mustChange = false
    @State private var resetting = false
    @State private var confirmDisable = false
    @State private var confirmDelete = false

    private var isMe: Bool { user.id == app.user?.id }

    var body: some View {
        Form {
            Section {
                TextField("Name", text: $name)
                TextField("Email", text: $email)
                    .keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Picker("Role", selection: $role) {
                    Text("User").tag("user")
                    Text("Admin").tag("admin")
                    Text("Pending").tag("pending")
                }
                .disabled(isMe)
                Toggle("Must change password", isOn: $mustChange)
                Button("Save") { Task { await save() } }
            } footer: {
                Text("\(user.status). Last sign-in \(adminShortDate(user.lastLoginAt)). \(user.conversations ?? 0) chats, \(user.messages30d ?? 0) messages and \(user.tokens30d ?? 0) tokens in 30 days.")
            }
            Section {
                Button("Reset password") { resetting = true }
                if !isMe {
                    Button(user.disabled ? "Enable" : "Disable", role: user.disabled ? nil : .destructive) {
                        if user.disabled { Task { await setDisabled(false) } } else { confirmDisable = true }
                    }
                    Button("Delete user", role: .destructive) { confirmDelete = true }
                }
            }
        }
        .navigationTitle(user.name)
        .onAppear {
            name = user.name; email = user.email; role = user.role; mustChange = user.mustChangePassword == true
        }
        .sheet(isPresented: $resetting) {
            NavigationStack { ResetPasswordView(user: user) { r in onChanged(); if let r { onPassword(r) } } }
        }
        .confirmationDialog("Disable \(user.email)?", isPresented: $confirmDisable, titleVisibility: .visible) {
            Button("Disable", role: .destructive) { Task { await setDisabled(true) } }
        } message: {
            Text("Signs them out everywhere.")
        }
        .confirmationDialog("Delete \(user.email)?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { Task { await delete() } }
        } message: {
            Text("Deletes the account, chats and sandbox. This cannot be undone.")
        }
    }

    private func save() async {
        guard let c = app.client else { return }
        var p = AdminUserPatch()
        if name != user.name { p.name = name }
        if email != user.email { p.email = email }
        if role != user.role { p.role = role }
        if mustChange != (user.mustChangePassword == true) { p.mustChangePassword = mustChange }
        do {
            user = try await c.adminUpdateUser(user.id, p)
            onChanged()
        } catch { app.report(error, from: c) }
    }

    private func setDisabled(_ d: Bool) async {
        guard let c = app.client else { return }
        do {
            user = try await c.adminUpdateUser(user.id, AdminUserPatch(disabled: d))
            onChanged()
        } catch { app.report(error, from: c) }
    }

    private func delete() async {
        guard let c = app.client else { return }
        do {
            try await c.adminDeleteUser(user.id)
            onChanged()
            dismiss()
        } catch { app.report(error, from: c) }
    }
}

struct ResetPasswordView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let user: AdminUser
    let onDone: (RevealedPassword?) -> Void
    @State private var generate = true
    @State private var password = ""
    @State private var mustChange = true

    var body: some View {
        Form {
            Section {
                PasswordChoice(generate: $generate, password: $password, mustChange: $mustChange)
            } footer: {
                Text("Signs \(user.email) out on every device.")
            }
        }
        .navigationTitle("Reset password")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Reset") { Task { await reset() } }.disabled(!(generate || password.count >= 10))
            }
        }
    }

    private func reset() async {
        guard let c = app.client else { return }
        do {
            let generated = try await c.adminResetPassword(user.id, password: generate ? nil : password, mustChange: mustChange)
            dismiss()
            onDone(generated.map { RevealedPassword(email: user.email, password: $0) })
        } catch { app.report(error, from: c) }
    }
}
