import SwiftUI
import HarnessKit

struct ProjectSharingView: View {
    @Environment(AppModel.self) private var app
    let project:Project
    @State private var members:ProjectMembers?
    @State private var chats:[Conversation]=[]
    @State private var email=""
    @State private var visibility="all"
    @State private var selected:Set<String>=[]
    @State private var error:String?
    @State private var busy=false
    @State private var removing:ProjectMember?
    var body:some View {
        Form {
            if let error {Section {Text(error).foregroundStyle(.red);Button("Retry") {Task{await load()}}}}
            Section {Text("Members can read and reply in shared chats. Personal connectors, account files and the coding runtime stay private.").font(.callout).foregroundStyle(.secondary)}
            if let members {
                Section("Members") {
                    ForEach(members.data) { member in
                        VStack(alignment:.leading,spacing:8) {
                            Text(member.name).font(.headline)
                            Text(member.email).font(.subheadline)
                            Text(member.visibility == "all" ? "All project chats" : "\(member.conversationIds.count) selected chats").foregroundStyle(.secondary)
                            if members.access.canManageMembers {
                                Button("Edit access") {email=member.email;visibility=member.visibility;selected=Set(member.conversationIds)}
                                Button("Remove access",role:.destructive) {removing=member}
                            }
                        }
                    }
                    if members.data.isEmpty {Text("No members yet")}
                }
                if members.access.canManageMembers {
                    Section {
                        TextField("Email",text:$email).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.emailAddress)
                        Picker("Chat access",selection:$visibility) {Text("All project chats").tag("all");Text("Selected chats").tag("selected")}
                        if visibility == "selected" {
                            ForEach(chats) {chat in Toggle(chat.displayTitle,isOn:Binding(get:{selected.contains(chat.id)},set:{if $0 {selected.insert(chat.id)}else{selected.remove(chat.id)}}))}
                        }
                        Button("Save sharing") {Task{await save()}}.disabled(busy || email.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || (visibility == "selected" && selected.isEmpty))
                    } header:{Text("Share with a Burrow account")} footer:{Text(visibility == "all" ? "Includes future project chats. Members can create chats." : "Only the chats you select will be shared.")}
                }
            } else if error == nil {ProgressView("Loading sharing…")}
        }
        .navigationTitle("Sharing")
        .task(id:app.accountKey){await load()}
        .confirmationDialog("Remove project access?",isPresented:Binding(get:{removing != nil},set:{if !$0 {removing=nil}}),titleVisibility:.visible) {
            Button("Remove access",role:.destructive) {if let member=removing {Task{await remove(member)}}}
        }
    }
    private func load() async {
        guard let client=app.client else{return}
        do {
            let result=try await client.projectMembers(project.id)
            var loaded:[Conversation]=[];var cursor:String?
            if result.access.canManageMembers {
                repeat {let page=try await client.projectConversations(project.id,before:cursor);loaded += page.data;cursor=page.nextBefore} while cursor != nil && !Task.isCancelled
            }
            guard !Task.isCancelled,app.client?.credentials==client.credentials else{return}
            members=result;chats=loaded;error=nil
        }catch {if !Task.isCancelled {self.error=error.localizedDescription}}
    }
    private func save() async {
        guard !busy,let client=app.client else{return};busy=true;defer{busy=false}
        do {try await client.shareProject(project.id,email:email.trimmingCharacters(in:.whitespacesAndNewlines),visibility:visibility,conversationIds:visibility == "selected" ? Array(selected) : []);email="";selected=[];await load()}catch{self.error=error.localizedDescription}
    }
    private func remove(_ member:ProjectMember) async {
        guard let client=app.client else{return}
        do {try await client.removeProjectMember(project.id,userId:member.userId);removing=nil;await load()}catch{self.error=error.localizedDescription}
    }
}
