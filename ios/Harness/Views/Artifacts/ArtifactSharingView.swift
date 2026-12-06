import HarnessKit
import SwiftUI

struct ArtifactSharingView: View {
    @Environment(\.dismiss) private var dismiss
    let model: ArtifactEditorModel
    @State private var members: [ArtifactMember] = []
    @State private var email = ""
    @State private var role = ArtifactMemberRole.view
    @State private var removing: ArtifactMember?
    @State private var error: String?
    @State private var busy = false
    var body: some View {
        Form {
            Section("Grant or change access") {
                TextField("Existing account email", text: $email).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.emailAddress)
                Picker("Access", selection: $role) { Text("Read-only").tag(ArtifactMemberRole.view); Text("Can edit").tag(ArtifactMemberRole.edit) }
                Button("Grant access") { Task {
                    busy = true; defer { busy = false }
                    do { _ = try await model.client.shareArtifact(model.id, email: email, role: role); email = ""; await load() } catch { self.error = error.localizedDescription }
                } }.disabled(email.trimmingCharacters(in: .whitespaces).isEmpty || !model.isOwner)
            }
            Section("Members") {
                ForEach(members, id: \.userId) { member in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(member.email).textSelection(.enabled)
                        Text(member.role == .edit ? "Can edit" : "Read-only").foregroundStyle(.secondary)
                        Button("Revoke access", role: .destructive) { removing = member }.frame(minHeight: 44)
                    }
                }
                if members.isEmpty { Text("Only the owner has access.").foregroundStyle(.secondary) }
            }
            Text("Sharing uses existing accounts. There is no public document link. Dashboard viewers also need access to each source sheet.").font(.callout).foregroundStyle(.secondary)
            if let error { Text(error).foregroundStyle(.red) }
        }.disabled(busy || !model.isOwner).navigationTitle("Sharing").task(id: model.accountKey + "|" + model.id) { members = []; removing = nil; email = ""; await load() }
        .onChange(of: model.revoked) { _, revoked in if revoked { members = []; removing = nil; email = ""; dismiss() } }
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() }.disabled(busy) } }
        .confirmationDialog("Revoke this member's access?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible) {
            Button("Revoke access", role: .destructive) { if let member = removing { Task {
                busy = true; defer { busy = false }
                do { try await model.client.revokeArtifactMember(model.id, memberId: member.userId); await load() } catch { self.error = error.localizedDescription }
            } } }
        } message: { Text(removing?.email ?? "") }
    }
    private func load() async {
        do { let value = try await model.client.artifactMembers(model.id); if !Task.isCancelled && !model.revoked { members = value; error = nil } }
        catch { if !Task.isCancelled { members = []; self.error = error.localizedDescription } }
    }
}
