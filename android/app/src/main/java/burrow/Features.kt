package com.example.harness

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import org.json.JSONArray
import org.json.JSONObject
import android.content.Intent
import android.net.Uri
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts

data class FormField(val key: String, val label: String, val initial: String = "", val multiline: Boolean = false,
    val secret: Boolean = false, val choices: List<String> = emptyList(), val array: Boolean = false, val required: Boolean = false)
data class ResourceSpec(val title: String, val path: String, val key: String = "data", val fields: List<FormField> = emptyList(),
    val editable: Boolean = true, val deletable: Boolean = true, val identity: String = "id")

val automations = ResourceSpec("Automations", "v1/schedules", fields = listOf(
    FormField("name", "Name", required = true), FormField("prompt", "What should Burrow do?", multiline = true, required = true),
    FormField("kind", "Schedule type", "cron", choices = listOf("cron", "interval", "once")), FormField("expr", "Schedule expression", "0 9 * * *", required = true),
    FormField("tz", "Time zone", java.util.TimeZone.getDefault().id, required = true)))
val knowledge = ResourceSpec("Knowledge", "v1/knowledge", fields = listOf(FormField("name", "Name", required = true), FormField("description", "Description", multiline = true)))
val memory = ResourceSpec("Memory", "v1/memory", fields = listOf(FormField("content", "Memory", multiline = true, required = true)))
val roles = ResourceSpec("Custom roles", "v1/roles", key = "roles", fields = listOf(FormField("name", "Role name", required = true), FormField("description", "Purpose"),
    FormField("instructions", "Instructions", multiline = true), FormField("mode", "Role type", "consult", choices = listOf("consult", "work")),
    FormField("models", "Models in fallback order (one per line)", "current\nlocal", multiline = true, array = true, required = true)))
val cloudApis = ResourceSpec("Cloud models", "v1/api-connections", key = "connections", fields = listOf(FormField("name", "Connection name", required = true),
    FormField("preset", "Provider", "openrouter", choices = listOf("openrouter", "openai", "anthropic", "custom")),
    FormField("base_url", "API base URL", "https://openrouter.ai/api/v1", required = true), FormField("api_key", "API key", secret = true),
    FormField("models", "Model IDs (one per line)", multiline = true, array = true)))
val credentials = ResourceSpec("Saved secrets", "v1/me/credentials", editable = false, fields = listOf(FormField("name", "Name", required = true),
    FormField("kind", "Type", "api", choices = listOf("api", "website", "ssh", "ssh_password")), FormField("username", "Username (optional)"),
    FormField("value", "Secret value", multiline = true, secret = true, required = true)))

@Composable fun BrowseScreen(admin: Boolean, open: (ResourceSpec) -> Unit) {
    Column {
        Heading("Browse")
        LazyColumn(contentPadding = PaddingValues(16.dp)) {
            items(listOf(automations, knowledge, memory, roles,
                ResourceSpec("Files", "v1/files", editable = false),
                ResourceSpec("Skills", "v1/skills", identity = "name", fields = listOf(FormField("name", "Name", required = true), FormField("description", "When to use this skill"), FormField("body", "Skill instructions", multiline = true, required = true))),
                ResourceSpec("Imports", "v1/imports", editable = false), ResourceSpec("Active runs", "v1/runs", editable = false, deletable = false))) { spec ->
                ListItem(headlineContent = { Text(spec.title) }, trailingContent = { Icon(Icons.Outlined.ChevronRight, null) }, modifier = Modifier.clickable { open(spec) })
            }
            if (admin) item { ListItem(headlineContent = { Text("Users") }, supportingContent = { Text("Administration") }, modifier = Modifier.clickable { open(ResourceSpec("Users", "v1/admin/users", fields = listOf(FormField("email", "Email", required = true), FormField("name", "Name", required = true), FormField("role", "Role", "user", choices = listOf("user", "admin")), FormField("password", "Temporary password", secret = true)))) }) }
        }
    }
}

@Composable fun ResourceScreen(model: BurrowModel, spec: ResourceSpec, onBack: () -> Unit) {
    var rows by remember(spec) { mutableStateOf<List<JSONObject>>(emptyList()) }
    var selected by remember(spec) { mutableStateOf<JSONObject?>(null) }
    var editing by remember(spec) { mutableStateOf<JSONObject?>(null) }
    var deleting by remember(spec) { mutableStateOf<JSONObject?>(null) }
    var loading by remember(spec) { mutableStateOf(true) }
    var error by remember(spec) { mutableStateOf<String?>(null) }
    var reload by remember(spec) { mutableIntStateOf(0) }
    LaunchedEffect(spec, reload) {
        loading = true; error = null
        try { rows = model.api!!.call(spec.path).rows(spec.key) }
        catch (e: kotlinx.coroutines.CancellationException) { throw e }
        catch (e: Exception) { error = e.message }
        finally { loading = false }
    }
    Column(Modifier.fillMaxSize()) {
        Heading(spec.title, onBack) {
            IconButton(onClick = { reload++ }) { Icon(Icons.Outlined.Refresh, "Refresh") }
            if (spec.fields.isNotEmpty()) IconButton(onClick = { editing = JSONObject() }) { Icon(Icons.Outlined.Add, "Add ${spec.title.lowercase()}") }
        }
        if (loading) LinearProgressIndicator(Modifier.fillMaxWidth())
        error?.let { Text(it, Modifier.padding(16.dp), color = MaterialTheme.colorScheme.error) }
        LazyColumn(contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            if (!loading && error == null && rows.isEmpty()) item { EmptyState("Nothing here yet", "Your saved ${spec.title.lowercase()} will appear here.") }
            items(rows) { row ->
                OutlinedCard(onClick = { selected = row }, modifier = Modifier.fillMaxWidth()) {
                    Column(Modifier.padding(14.dp)) {
                        Text(resourceTitle(row), style = MaterialTheme.typography.titleMedium)
                        val detail = row.text("description", row.text("content", row.text("prompt", row.text("status"))))
                        if (detail.isNotBlank()) Text(detail, maxLines = 3, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        Row {
                            if (spec.path == "v1/schedules") {
                                TextButton(onClick = { model.action { it.call("${spec.path}/${row.text(spec.identity)}", "PATCH", obj("enabled" to !row.optBoolean("enabled"))); reload++ } }) { Text(if (row.optBoolean("enabled")) "Pause" else "Enable") }
                                TextButton(onClick = { model.action { it.call("${spec.path}/${row.text(spec.identity)}/run", "POST"); reload++ } }) { Text("Run now") }
                            }
                            if (spec.editable && spec.fields.isNotEmpty()) IconButton(onClick = { editing = row }) { Icon(Icons.Outlined.Edit, "Edit ${resourceTitle(row)}") }
                            if (spec.deletable) IconButton(onClick = { deleting = row }) { Icon(Icons.Outlined.DeleteOutline, "Delete ${resourceTitle(row)}") }
                        }
                    }
                }
            }
        }
    }
    selected?.let { row -> AlertDialog(onDismissRequest = { selected = null }, title = { Text(resourceTitle(row)) }, text = {
        Column(Modifier.verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            listOf("description", "content", "body", "prompt", "instructions", "status", "kind", "base_url", "key_hint", "host", "cwd", "created_at").forEach { field ->
                if (row.text(field).isNotBlank()) { Text(field.replace('_', ' ').replaceFirstChar { it.uppercase() }, style = MaterialTheme.typography.labelMedium); Markdown(row.text(field)) }
            }
        }
    }, confirmButton = { TextButton(onClick = { selected = null }) { Text("Done") } }) }
    editing?.let { row -> NativeForm(spec.title, if (spec.path == "v1/admin/users" && row.has("id")) spec.fields.filter { it.key != "password" } else spec.fields, row, { editing = null }) { body, finished ->
        model.action { client ->
            if (spec.path == "v1/me/credentials") { body.put("config", obj("username" to body.text("username"))); body.remove("username") }
            if (spec.path == "v1/schedules" && !row.has("id")) { body.put("enabled", true); body.put("notify", true) }
            val id = row.text(spec.identity)
            client.call(if (id.isEmpty()) spec.path else "${spec.path}/${Uri.encode(id)}", if (id.isEmpty()) "POST" else "PATCH", body)
            finished(); editing = null; reload++; model.refresh()
        }
    } }
    deleting?.let { row -> AlertDialog(onDismissRequest = { deleting = null }, title = { Text("Delete ${resourceTitle(row)}?") }, text = { Text("This removes the saved item from your account.") }, confirmButton = {
        TextButton(onClick = { model.action { it.call("${spec.path}/${Uri.encode(row.text(spec.identity))}", "DELETE"); deleting = null; reload++ } }) { Text("Delete", color = MaterialTheme.colorScheme.error) }
    }, dismissButton = { TextButton(onClick = { deleting = null }) { Text("Cancel") } }) }
}

private fun resourceTitle(row: JSONObject) = row.text("name", row.text("title", row.text("label", row.text("email", row.text("content", "Item").take(80)))))

@Composable fun NativeForm(title: String, fields: List<FormField>, initial: JSONObject, dismiss: () -> Unit, submit: (JSONObject, () -> Unit) -> kotlinx.coroutines.Job) {
    val values = remember(initial) { mutableStateMapOf<String, String>().apply { fields.forEach { f ->
        put(f.key, if (f.secret) "" else if (f.array && initial.has(f.key)) initial.optJSONArray(f.key)?.let { a -> (0 until a.length()).joinToString("\n") { a.optString(it) } }.orEmpty() else initial.text(f.key, f.initial))
    } } }
    var saving by remember { mutableStateOf(false) }
    AlertDialog(onDismissRequest = { if (!saving) dismiss() }, title = { Text(title) }, text = {
        Column(Modifier.verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            fields.forEach { field ->
                if (field.choices.isNotEmpty()) Choice(field.label, values[field.key].orEmpty(), field.choices) { values[field.key] = it }
                else Field(field.label, values[field.key].orEmpty(), { values[field.key] = it }, secret = field.secret, multiline = field.multiline)
            }
        }
    }, confirmButton = {
        TextButton(enabled = !saving && fields.filter { it.required }.all { values[it.key].orEmpty().isNotBlank() }, onClick = {
            val body = JSONObject()
            fields.forEach { f -> val value = values[f.key].orEmpty(); if (!f.secret || value.isNotEmpty()) body.put(f.key, if (f.array) JSONArray(value.lines().map(String::trim).filter(String::isNotEmpty)) else value) }
            saving = true
            submit(body) { saving = false }.invokeOnCompletion { saving = false }
        }) { Text(if (saving) "Saving…" else "Save") }
    }, dismissButton = { TextButton(onClick = dismiss, enabled = !saving) { Text("Cancel") } })
}

@Composable fun Choice(label: String, value: String, options: List<String>, select: (String) -> Unit) {
    var open by remember { mutableStateOf(false) }
    Column { Text(label, style = MaterialTheme.typography.labelMedium); Box { OutlinedButton(onClick = { open = true }) { Text(value); Icon(Icons.Outlined.ExpandMore, null) }
        DropdownMenu(open, { open = false }) { options.forEach { option -> DropdownMenuItem(text = { Text(option) }, onClick = { open = false; select(option) }) } } }
    }
}

@Composable fun ProjectsScreen(model: BurrowModel, state: UiState) {
    var adding by remember { mutableStateOf(false) }; var selected by remember { mutableStateOf<JSONObject?>(null) }
    Column {
        Heading("Projects") { IconButton(onClick = { adding = true }) { Icon(Icons.Outlined.Add, "New project") } }
        LazyColumn(contentPadding = PaddingValues(16.dp)) {
            items(state.projects, key = { it.text("id") }) { project ->
                ListItem(headlineContent = { Text(project.text("name")) }, supportingContent = { Text(project.text("kind")) },
                    leadingContent = { Icon(Icons.Outlined.FolderOpen, null) }, trailingContent = { IconButton(onClick = { model.newChat(project.text("id")) }) { Icon(Icons.Outlined.Add, "Start chat") } }, modifier = Modifier.clickable { selected = project })
            }
            if (state.projects.isEmpty()) item { EmptyState("Organize your work", "Create a project to keep chats and knowledge together.") }
        }
    }
    if (adding) NativeForm("New project", listOf(FormField("name", "Name", required = true)), JSONObject(), { adding = false }) { body, done -> model.action { body.put("kind", "sandbox"); it.call("v1/projects", "POST", body); done(); adding = false; model.refresh() } }
    selected?.let { project -> ProjectDialog(model, state, project) { selected = null } }
}

@Composable fun ProjectDialog(model: BurrowModel, state: UiState, project: JSONObject, dismiss: () -> Unit) {
    var map by remember { mutableStateOf<JSONObject?>(null) }; var instructions by remember { mutableStateOf(project.text("instructions")) }
    var saved by remember { mutableStateOf(false) }
    LaunchedEffect(project.text("id")) { model.action { map = it.call("v1/projects/${project.text("id")}/map") } }
    AlertDialog(onDismissRequest = dismiss, title = { Text(project.text("name")) }, text = {
        Column(Modifier.verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Text("Chats", style = MaterialTheme.typography.titleSmall)
            state.chats.filter { it.text("project_id") == project.text("id") }.forEach { chat -> TextButton(onClick = { dismiss(); model.openChat(chat.text("id")) }) { Text(chat.text("title", "New chat")) } }
            Field("Project instructions", instructions, { instructions = it; saved = false }, multiline = true)
            TextButton(onClick = { model.action { it.call("v1/projects/${project.text("id")}", "PATCH", obj("expected_revision" to project.optInt("revision"), "instructions" to instructions)); saved = true; model.refresh() } }) { Text(if (saved) "Saved" else "Save instructions") }
            Text("Project map", style = MaterialTheme.typography.titleSmall)
            map?.rows("nodes")?.forEach { node -> Text(node.text("label"), style = MaterialTheme.typography.titleSmall); Text(node.text("description"), style = MaterialTheme.typography.bodySmall) }
            if (map?.rows("nodes")?.isEmpty() == true) Text("No map yet. Ask Burrow to inspect this project in a chat.")
        }
    }, confirmButton = { TextButton(onClick = { dismiss(); model.newChat(project.text("id")) }) { Text("New chat") } }, dismissButton = { TextButton(onClick = dismiss) { Text("Done") } })
}

@Composable fun InboxScreen(model: BurrowModel, state: UiState) {
    Column {
        Heading("Inbox") { IconButton(onClick = { model.refresh() }) { Icon(Icons.Outlined.Refresh, "Refresh inbox") }; IconButton(onClick = { model.action { it.call("v1/inbox/read-all", "POST"); model.refresh() } }) { Icon(Icons.Outlined.DoneAll, "Mark all read") } }
        LazyColumn(contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            items(state.approvals, key = { "approval-${it.text("approval_id")}" }) { ApprovalCard(it, model) }
            items(state.inbox, key = { it.text("id") }) { item ->
                OutlinedCard(onClick = { model.action { it.call("v1/inbox/${item.text("id")}", "PATCH", obj("read" to true)); model.refresh() }; if (item.text("conversation_id").isNotBlank()) model.openChat(item.text("conversation_id")) }) {
                    Column(Modifier.fillMaxWidth().padding(14.dp)) { Text(item.text("title"), style = MaterialTheme.typography.titleMedium); Markdown(item.text("body")); if (item.isNull("read_at")) Text("Unread", color = MaterialTheme.colorScheme.primary, style = MaterialTheme.typography.labelSmall) }
                }
            }
            if (state.inbox.isEmpty() && state.approvals.isEmpty()) item { EmptyState("You're all caught up", "Questions, approvals and results appear here.") }
        }
    }
}

@Composable fun PasswordPage(model: BurrowModel, back: (() -> Unit)? = null) {
    var current by remember { mutableStateOf("") }; var password by remember { mutableStateOf("") }; var confirm by remember { mutableStateOf("") }
    Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Heading("Change password", back)
        Field("Current password", current, { current = it }, secret = true)
        Field("New password", password, { password = it }, secret = true)
        Field("Confirm password", confirm, { confirm = it }, secret = true)
        Button(onClick = { model.password(current, password) }, enabled = password.isNotBlank() && password == confirm) { Text("Save password") }
    }
}

@Composable fun SettingsScreen(model: BurrowModel, state: UiState, open: (ResourceSpec) -> Unit) {
    var serverConfiguration by remember { mutableStateOf(false) }
    var password by remember { mutableStateOf(false) }; var logout by remember { mutableStateOf(false) }
    var deletion by remember { mutableStateOf(false) }; var confirmation by remember { mutableStateOf("") }
    var instructions by remember { mutableStateOf<String?>(null) }; var editInstructions by remember { mutableStateOf(false) }
    val context = LocalContext.current
    val notifications = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { if (it) model.registerPush() }
    if (password) { PasswordPage(model) { password = false }; return }
    if (serverConfiguration && state.user?.text("role") == "admin") { ServerConfigurationScreen(model) { serverConfiguration = false }; return }
    Column {
        Heading("Settings")
        LazyColumn(contentPadding = PaddingValues(16.dp)) {
            if (state.user?.text("role") == "admin") item { ListItem(headlineContent = { Text("Server configuration") }, supportingContent = { Text("Admin · Local AI, service addresses and run limits") }, modifier = Modifier.clickable { serverConfiguration = true }) }
            item { Text(state.user?.text("name").orEmpty(), style = MaterialTheme.typography.titleLarge); Text(state.user?.text("email").orEmpty(), color = MaterialTheme.colorScheme.onSurfaceVariant); Spacer(Modifier.height(20.dp)) }
            items(listOf(cloudApis, roles, credentials)) { spec -> ListItem(headlineContent = { Text(spec.title) }, trailingContent = { Icon(Icons.Outlined.ChevronRight, null) }, modifier = Modifier.clickable { open(spec) }) }
            item { ListItem(headlineContent = { Text("Custom instructions") }, modifier = Modifier.clickable { model.action { instructions = it.call("v1/me/instructions").text("instructions"); editInstructions = true } }) }
            item { ListItem(headlineContent = { Text("Signed-in devices") }, modifier = Modifier.clickable { open(ResourceSpec("Signed-in devices", "v1/auth/sessions", editable = false)) }) }
            item { ListItem(headlineContent = { Text("Change password") }, modifier = Modifier.clickable { password = true }) }
            item { ListItem(headlineContent = { Text("Privacy policy") }, modifier = Modifier.clickable { context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse("https://github.com/r0kud0mukur0/burrow/blob/main/docs/PRIVACY.md"))) }) }
            item {
                if (BuildConfig.PUSH_CONFIGURED) TextButton(onClick = {
                    if (android.os.Build.VERSION.SDK_INT >= 33) notifications.launch(android.Manifest.permission.POST_NOTIFICATIONS) else model.registerPush()
                }) { Text("Enable notifications") }
                else Text("Push notifications are not configured in this build. Questions and results are available in Inbox.", Modifier.padding(16.dp), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            item { TextButton(onClick = { logout = true }) { Text("Sign out") }; TextButton(onClick = { deletion = true }) { Text("Delete account", color = MaterialTheme.colorScheme.error) } }
            item { Text("Burrow ${BuildConfig.VERSION_NAME}", Modifier.padding(16.dp), style = MaterialTheme.typography.labelSmall) }
        }
    }
    if (editInstructions) NativeForm("Custom instructions", listOf(FormField("instructions", "Instructions", multiline = true)), obj("instructions" to instructions), { editInstructions = false }) { body, done -> model.action { it.call("v1/me/instructions", "PUT", body); done(); editInstructions = false } }
    if (logout) AlertDialog(onDismissRequest = { logout = false }, title = { Text("Sign out on this device?") }, confirmButton = { TextButton(onClick = { model.logout(); logout = false }) { Text("Sign out") } }, dismissButton = { TextButton(onClick = { logout = false }) { Text("Cancel") } })
    if (deletion) AlertDialog(onDismissRequest = { deletion = false }, title = { Text("Permanently delete your account?") }, text = {
        Column { Text("This deletes your account, chats, saved data and workspace. This cannot be undone. Enter your password, or your email for a Google-only account."); Field("Confirm your identity", confirmation, { confirmation = it }, secret = true) }
    }, confirmButton = { TextButton(enabled = confirmation.isNotBlank(), onClick = { model.deleteAccount(confirmation) }) { Text("Delete account", color = MaterialTheme.colorScheme.error) } }, dismissButton = { TextButton(onClick = { deletion = false }) { Text("Cancel") } })
}
