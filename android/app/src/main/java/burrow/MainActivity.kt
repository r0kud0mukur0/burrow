package com.example.harness

import android.os.Bundle
import android.content.Intent
import android.widget.TextView
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.*
import androidx.compose.foundation.interaction.collectIsDraggedAsState
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.*
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.Alignment
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewmodel.compose.viewModel
import io.noties.markwon.Markwon
import io.noties.markwon.ext.tables.TablePlugin
import io.noties.markwon.linkify.LinkifyPlugin
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import org.json.JSONObject

class MainActivity: ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        Push.receiveIntent(intent)
        setContent { BurrowTheme { BurrowApp() } }
    }
    override fun onNewIntent(intent: Intent) { super.onNewIntent(intent); setIntent(intent); Push.receiveIntent(intent) }
}

@Composable fun BurrowTheme(content: @Composable () -> Unit) {
    val dark = isSystemInDarkTheme()
    val colors = if (dark) darkColorScheme(primary = Color(0xFFFFEFB3), onPrimary = Color(0xFF013E37),
        background = Color(0xFF1D231E), surface = Color(0xFF1D231E), surfaceContainer = Color(0xFF282F27),
        surfaceVariant = Color(0xFF303A30), onSurface = Color(0xFFECEDE5), onSurfaceVariant = Color(0xFFB8BBAE), secondary = Color(0xFF9CCDC0),
        secondaryContainer = Color(0xFF20483F), onSecondaryContainer = Color(0xFFFFEFB3), outlineVariant = Color(0xFF41483D))
    else lightColorScheme(primary = Color(0xFF013E37), onPrimary = Color(0xFFFFEFB3), background = Color(0xFFF8F7F1),
        surface = Color(0xFFF8F7F1), surfaceContainer = Color(0xFFF0F0E8), surfaceVariant = Color(0xFFE5E9DF),
        onSurface = Color(0xFF202820), onSurfaceVariant = Color(0xFF565F53), secondary = Color(0xFF286B5E),
        secondaryContainer = Color(0xFFDCE9DC), onSecondaryContainer = Color(0xFF013E37), outlineVariant = Color(0xFFC7CEC0))
    MaterialTheme(colorScheme = colors, content = content)
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable fun BurrowApp(model: BurrowModel = viewModel()) {
    val state by model.state.collectAsStateWithLifecycle()
    val destination by Push.route.collectAsStateWithLifecycle()
    LaunchedEffect(destination, state.user) {
        val target = destination
        if (target != null && state.user != null) {
            if (target.owner == state.user!!.text("id") && target.conversation.isNotEmpty()) model.openChat(target.conversation)
            Push.route.value = null
        }
    }
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    DisposableEffect(lifecycle) {
        val observer = LifecycleEventObserver { _, event ->
            if (event == Lifecycle.Event.ON_START) model.foreground(true)
            if (event == Lifecycle.Event.ON_STOP) model.foreground(false)
        }
        lifecycle.addObserver(observer)
        onDispose { lifecycle.removeObserver(observer) }
    }
    val snackbar = remember { SnackbarHostState() }
    LaunchedEffect(state.error) { state.error?.let { snackbar.showSnackbar(it, duration = SnackbarDuration.Long); model.clearError() } }
    var tab by rememberSaveable { mutableStateOf("Chats") }
    var resource by remember { mutableStateOf<ResourceSpec?>(null) }
    BackHandler(state.chat != null || resource != null) { if (state.chat != null) model.closeChat() else resource = null }
    Scaffold(snackbarHost = { SnackbarHost(snackbar) }, bottomBar = {
        if (state.user != null && state.aiConsentAccepted && !state.user!!.optBoolean("must_change_password")) NavigationBar {
            listOf("Chats" to Icons.AutoMirrored.Outlined.Chat, "Projects" to Icons.Outlined.FolderOpen,
                "Inbox" to Icons.Outlined.NotificationsNone, "Browse" to Icons.Outlined.GridView, "Settings" to Icons.Outlined.Settings).forEach { (title, icon) ->
                NavigationBarItem(selected = tab == title, onClick = { model.closeChat(); resource = null; tab = title }, icon = { Icon(icon, title) }, label = { Text(title) })
            }
        }
    }) { padding ->
        Box(Modifier.fillMaxSize().padding(padding)) {
            when {
                !state.ready -> CircularProgressIndicator(Modifier.align(Alignment.Center))
                state.user == null -> SignIn(model, state.busy)
                state.user!!.optBoolean("must_change_password") -> PasswordPage(model)
                !state.aiConsentAccepted -> AIConsentScreen(model, state)
                state.chat != null -> ChatScreen(model, state)
                resource != null -> ResourceScreen(model, resource!!, onBack = { resource = null })
                tab == "Chats" -> ChatsScreen(model, state)
                tab == "Projects" -> ProjectsScreen(model, state)
                tab == "Inbox" -> InboxScreen(model, state)
                tab == "Browse" -> BrowseScreen(state.user!!.text("role") == "admin") { resource = it }
                else -> SettingsScreen(model, state) { resource = it }
            }
        }
    }
}

@Composable fun AIConsentScreen(model: BurrowModel, state: UiState) {
    val context = LocalContext.current
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(24.dp), verticalArrangement = Arrangement.spacedBy(16.dp)) {
        Text("Before using AI", style = MaterialTheme.typography.headlineSmall)
        Text("Your server", style = MaterialTheme.typography.titleMedium)
        Text(model.api?.credentials?.server.orEmpty())
        Text(AIConsent.disclosure)
        Text("Services listed by this server", style = MaterialTheme.typography.titleMedium)
        if (!state.modelsLoaded) Text("Loading the server's AI services…")
        else if (state.aiServices.isEmpty()) Text("No named services are available. Ask your server administrator which models will process your data.")
        else state.aiServices.forEach { Text(it) }
        TextButton(onClick = { context.startActivity(Intent(Intent.ACTION_VIEW, android.net.Uri.parse("https://github.com/r0kud0mukur0/burrow/blob/main/docs/PRIVACY.md"))) }) { Text("Read privacy policy") }
        Button(onClick = model::acceptAIConsent, enabled = state.modelsLoaded && state.aiServices.isNotEmpty()) { Text("Allow AI processing") }
        TextButton(onClick = { model.refresh() }) { Text("Refresh services") }
        TextButton(onClick = { model.logout() }) { Text("Not now — sign out") }
    }
}

@Composable fun Heading(title: String, back: (() -> Unit)? = null, actions: @Composable RowScope.() -> Unit = {}) {
    Row(Modifier.fillMaxWidth().heightIn(min = 56.dp).padding(horizontal = 12.dp), verticalAlignment = Alignment.CenterVertically) {
        if (back != null) IconButton(onClick = back) { Icon(Icons.AutoMirrored.Outlined.ArrowBack, "Back") }
        Text(title, Modifier.weight(1f).padding(8.dp), style = MaterialTheme.typography.titleLarge, maxLines = 2, overflow = TextOverflow.Ellipsis)
        actions()
    }
}

@Composable fun Field(label: String, value: String, change: (String) -> Unit, secret: Boolean = false, multiline: Boolean = false) {
    OutlinedTextField(value, change, Modifier.fillMaxWidth(), label = { Text(label) }, singleLine = !multiline,
        minLines = if (multiline) 3 else 1, maxLines = if (multiline) 8 else 1,
        visualTransformation = if (secret) PasswordVisualTransformation() else VisualTransformation.None,
        keyboardOptions = KeyboardOptions(keyboardType = if (secret) KeyboardType.Password else KeyboardType.Text))
}

@Composable fun SignIn(model: BurrowModel, busy: Boolean) {
    var server by rememberSaveable { mutableStateOf("") }; var email by rememberSaveable { mutableStateOf("") }
    var password by remember { mutableStateOf("") }; var accessId by remember { mutableStateOf("") }; var accessSecret by remember { mutableStateOf("") }
    var advanced by rememberSaveable { mutableStateOf(false) }; var local by rememberSaveable { mutableStateOf(false) }
    var registering by rememberSaveable { mutableStateOf(false) }; var invite by remember { mutableStateOf("") }; var name by rememberSaveable { mutableStateOf("") }
    Column(Modifier.fillMaxSize().imePadding().verticalScroll(rememberScrollState()).padding(24.dp), verticalArrangement = Arrangement.spacedBy(14.dp)) {
        Spacer(Modifier.height(20.dp)); Text("Burrow", style = MaterialTheme.typography.headlineLarge)
        Text("Your assistant. Your server.", color = MaterialTheme.colorScheme.onSurfaceVariant)
        Text("Your messages and attachments go to the server you choose and the model providers configured there. The server administrator can access stored data.", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        Field("Server address", server, { server = it })
        Field("Email", email, { email = it })
        Field("Password", password, { password = it }, secret = true)
        if (registering) { Field("Your name", name, { name = it }); Field("Invite code", invite, { invite = it }) }
        TextButton(onClick = { advanced = !advanced }) { Text("Connection options") }
        if (advanced) {
            Field("Cloudflare Access client ID (optional)", accessId, { accessId = it })
            Field("Cloudflare Access secret", accessSecret, { accessSecret = it }, secret = true)
            Row(verticalAlignment = Alignment.CenterVertically) { Checkbox(local, { local = it }); Text("Allow HTTP on my trusted local network") }
            if (local) Text("HTTP sends your credentials without encryption. Use it only on a trusted local network.", style = MaterialTheme.typography.bodySmall)
        }
        Button(onClick = { model.login(server, email, password, accessId, accessSecret, local, if (registering) invite else "", name) },
            enabled = !busy && server.isNotBlank() && email.isNotBlank() && password.isNotBlank() && (!registering || invite.isNotBlank()), modifier = Modifier.fillMaxWidth()) {
            if (busy) CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp) else Text(if (registering) "Create account" else "Sign in")
        }
        TextButton(onClick = { registering = !registering }) { Text(if (registering) "I already have an account" else "Use an invitation") }
    }
}

@Composable fun ChatsScreen(model: BurrowModel, state: UiState) {
    var search by rememberSaveable { mutableStateOf("") }
    var projectPicker by remember { mutableStateOf(false) }
    Column {
        Heading(if (state.showArchived) "Archived chats" else "Chats") {
            IconButton(onClick = { model.refresh() }) { Icon(Icons.Outlined.Refresh, "Refresh chats") }
            IconButton(onClick = { projectPicker = true }) { Icon(Icons.Outlined.EditNote, "New chat") }
        }
        OutlinedTextField(search, { search = it }, Modifier.fillMaxWidth().padding(horizontal = 16.dp), placeholder = { Text("Search chats") }, leadingIcon = { Icon(Icons.Outlined.Search, null) }, singleLine = true)
        Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp), verticalAlignment = Alignment.CenterVertically) {
            Text("Show archived chats", Modifier.weight(1f), style = MaterialTheme.typography.bodyMedium)
            Switch(checked = state.showArchived, onCheckedChange = model::showArchived, modifier = Modifier.semantics { contentDescription = "Show archived chats" })
        }
        LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(16.dp)) {
            state.projects.forEach { project ->
                val chats = state.chats.filter { it.text("project_id") == project.text("id") && it.text("title").contains(search, true) }
                if (chats.isNotEmpty() || search.isBlank()) {
                    item(key = "project-${project.text("id")}") {
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Text(project.text("name"), Modifier.weight(1f), color = MaterialTheme.colorScheme.primary, style = MaterialTheme.typography.titleSmall)
                            IconButton(onClick = { model.newChat(project.text("id")) }) { Icon(Icons.Outlined.Add, "New chat in ${project.text("name")}") }
                        }
                    }
                    items(chats, key = { it.text("id") }) { ChatRow(it, state, model) }
                }
            }
            val personal = state.chats.filter { c -> state.projects.none { it.text("id") == c.text("project_id") } && c.text("title").contains(search, true) }
            if (personal.isNotEmpty()) item { Text("Recents", Modifier.padding(vertical = 12.dp), style = MaterialTheme.typography.titleSmall) }
            items(personal, key = { it.text("id") }) { ChatRow(it, state, model) }
            if (state.chats.isEmpty()) item { EmptyState(if (state.showArchived) "No archived chats" else "Start a conversation", if (state.showArchived) "Archived chats appear here. Restore one from its menu." else "Create a chat or choose a project.") }
            if (state.nextChats.isNotEmpty()) item { TextButton(onClick = { model.moreChats() }) { Text("Load more chats") } }
        }
    }
    if (projectPicker) AlertDialog(onDismissRequest = { projectPicker = false }, title = { Text("New chat") }, text = {
        Column(Modifier.verticalScroll(rememberScrollState())) {
            TextButton(onClick = { projectPicker = false; model.newChat() }) { Text("Personal chat") }
            state.projects.forEach { p -> TextButton(onClick = { projectPicker = false; model.newChat(p.text("id")) }) { Text(p.text("name")) } }
        }
    }, confirmButton = {}, dismissButton = { TextButton(onClick = { projectPicker = false }) { Text("Cancel") } })
}

@Composable private fun ChatRow(chat: JSONObject, state: UiState, model: BurrowModel) {
    var menu by remember { mutableStateOf(false) }
    Row(Modifier.fillMaxWidth().clickable { model.openChat(chat.text("id")) }.padding(vertical = 16.dp), verticalAlignment = Alignment.CenterVertically) {
        Text(chat.text("title", "New chat"), Modifier.weight(1f), maxLines = 2, overflow = TextOverflow.Ellipsis)
        if (state.runs.containsValue(chat.text("id"))) {
            CircularProgressIndicator(Modifier.size(16.dp), strokeWidth = 2.dp)
            Text("Working", Modifier.padding(start = 6.dp), style = MaterialTheme.typography.labelSmall)
        }
        if (state.approvals.any { it.text("conversation_id") == chat.text("id") }) Icon(Icons.Outlined.HelpOutline, "Needs your attention", tint = MaterialTheme.colorScheme.primary)
        Box {
            IconButton(onClick = { menu = true }) { Icon(Icons.Outlined.MoreHoriz, "Actions for ${chat.text("title", "chat")}") }
            DropdownMenu(expanded = menu, onDismissRequest = { menu = false }) {
                DropdownMenuItem(text = { Text(if (chat.optBoolean("archived")) "Restore chat" else "Archive chat") },
                    onClick = { menu = false; model.archiveChat(chat) })
            }
        }
    }
    HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant.copy(alpha = .5f))
}

@Composable fun EmptyState(title: String, detail: String) {
    Column(Modifier.fillMaxWidth().padding(vertical = 40.dp), horizontalAlignment = Alignment.CenterHorizontally) {
        Text(title, style = MaterialTheme.typography.titleMedium)
        Text(detail, Modifier.padding(top = 8.dp), color = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}

@Composable fun Markdown(text: String, color: Color = MaterialTheme.colorScheme.onSurface) {
    val context = LocalContext.current
    val renderer = remember(context) { Markwon.builder(context).usePlugin(TablePlugin.create(context)).usePlugin(LinkifyPlugin.create()).build() }
    AndroidView(factory = { TextView(it).apply { textSize = 16f; setTextIsSelectable(true); setLineSpacing(0f, 1.25f); typeface = android.graphics.Typeface.create("serif", android.graphics.Typeface.NORMAL) } },
        update = { view -> view.setTextColor(color.toArgb()); renderer.setMarkdown(view, text) }, modifier = Modifier.fillMaxWidth())
}

@Composable fun ChatScreen(model: BurrowModel, state: UiState) {
    val chat = state.chat ?: return
    var draft by rememberSaveable(chat.text("id")) { mutableStateOf("") }
    var modelPicker by remember { mutableStateOf(false) }; var modeMenu by remember { mutableStateOf(false) }; var policyMenu by remember { mutableStateOf(false) }
    var chatMenu by remember { mutableStateOf(false) }; var rename by remember { mutableStateOf(false) }; var renameText by remember { mutableStateOf("") }
    val focus = LocalFocusManager.current
    val list = rememberLazyListState()
    val scope = rememberCoroutineScope()
    val dragged by list.interactionSource.collectIsDraggedAsState()
    var following by remember(chat.text("id")) { mutableStateOf(true) }
    LaunchedEffect(dragged) { if (dragged) { following = false; focus.clearFocus() } else if (!list.canScrollForward) following = true }
    val latest = state.messages.lastOrNull()?.text("content").orEmpty()
    val approvals = state.approvals.filter { it.text("conversation_id") == chat.text("id") }
    LaunchedEffect(state.messages.size, latest, state.thinking, state.activity, approvals.size) { if (following && list.layoutInfo.totalItemsCount > 0) list.scrollToItem(list.layoutInfo.totalItemsCount - 1) }
    val picker = rememberLauncherForActivityResult(ActivityResultContracts.OpenMultipleDocuments()) { uris -> uris.forEach(model::upload) }
    Column(Modifier.fillMaxSize().imePadding()) {
        Heading(chat.text("title", "New chat"), { model.closeChat() }) {
            Box { IconButton(onClick = { chatMenu = true }) { Icon(Icons.Outlined.MoreHoriz, "Chat actions") }
                DropdownMenu(chatMenu, { chatMenu = false }) {
                    DropdownMenuItem(text = { Text("Rename") }, onClick = { chatMenu = false; renameText = chat.text("title"); rename = true })
                    DropdownMenuItem(text = { Text(if (chat.optBoolean("pinned")) "Unpin" else "Pin") }, onClick = { chatMenu = false; model.action { it.call("v1/conversations/${chat.text("id")}", "PATCH", obj("pinned" to !chat.optBoolean("pinned"))); model.openChat(chat.text("id")); model.refresh() } })
                    DropdownMenuItem(text = { Text(if (chat.optBoolean("archived")) "Restore chat" else "Archive chat") }, onClick = { chatMenu = false; model.archiveChat(chat) })
                }
            }
        }
        Box(Modifier.weight(1f)) {
            LazyColumn(state = list, modifier = Modifier.fillMaxSize(), contentPadding = PaddingValues(horizontal = 20.dp, vertical = 12.dp), verticalArrangement = Arrangement.spacedBy(24.dp)) {
                if (state.messages.isEmpty() && !state.busy) item { EmptyState("What would you like to work on?", "This chat uses your project's context.") }
                items(state.messages, key = { it.text("id") }) { message -> MessageCard(message, state, model) }
                if (state.thinking.isNotBlank()) item { Text(state.thinking.takeLast(1800), color = if (isSystemInDarkTheme()) Color(0xFFB8AD96) else Color(0xFF6A6050), fontStyle = FontStyle.Italic, style = MaterialTheme.typography.bodyMedium) }
                items(approvals, key = { "approval-${it.text("approval_id")}" }) { ApprovalCard(it, model) }
                if (state.activeRun.isNotEmpty()) item { Working(state) }
                item { Spacer(Modifier.height(1.dp)) }
            }
            if (list.canScrollForward && approvals.isEmpty()) FilledTonalButton(onClick = { following = true; focus.clearFocus(); scope.launch { list.animateScrollToItem((list.layoutInfo.totalItemsCount - 1).coerceAtLeast(0)) } }, modifier = Modifier.align(Alignment.BottomCenter).padding(8.dp)) {
                Icon(Icons.Outlined.ArrowDownward, null, Modifier.size(18.dp)); Text("Jump to latest", Modifier.padding(start = 6.dp))
            }
        }
        if (state.queue.isNotEmpty()) Column(Modifier.heightIn(max = 130.dp).verticalScroll(rememberScrollState()).padding(horizontal = 16.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) { Text("${state.queue.size} queued", Modifier.weight(1f), style = MaterialTheme.typography.labelMedium); TextButton(onClick = { model.sendQueueNow() }) { Text("Send now") } }
            state.queue.forEach { queued -> Row(verticalAlignment = Alignment.CenterVertically) { Text(queued.text("content"), Modifier.weight(1f), maxLines = 2); IconButton(onClick = { model.removeQueue(queued.text("id")) }) { Icon(Icons.Outlined.Close, "Remove queued message") } } }
        }
        Surface(Modifier.padding(horizontal = 12.dp, vertical = 8.dp), shape = RoundedCornerShape(20.dp), color = MaterialTheme.colorScheme.surfaceContainer, border = BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant)) {
            Column(Modifier.padding(8.dp)) {
                if (state.uploads > 0) { LinearProgressIndicator(Modifier.fillMaxWidth()); Text("Uploading ${state.uploads} attachment(s)…", style = MaterialTheme.typography.labelSmall) }
                state.attachments.forEach { file -> Row(verticalAlignment = Alignment.CenterVertically) { Text(file.text("name"), Modifier.weight(1f), maxLines = 1); IconButton(onClick = { model.removeAttachment(file.text("id")) }) { Icon(Icons.Outlined.Close, "Remove attachment") } } }
                TextField(draft, { draft = it }, modifier = Modifier.fillMaxWidth().heightIn(max = 150.dp), placeholder = { Text("Message Burrow") },
                    colors = TextFieldDefaults.colors(focusedContainerColor = Color.Transparent, unfocusedContainerColor = Color.Transparent, focusedIndicatorColor = Color.Transparent, unfocusedIndicatorColor = Color.Transparent))
                Row(verticalAlignment = Alignment.CenterVertically) {
                    IconButton(onClick = { picker.launch(arrayOf("*/*")) }) { Icon(Icons.Outlined.Add, "Attach files") }
                    Box { TextButton(onClick = { modeMenu = true }) { Text(state.mode.replaceFirstChar { it.uppercase() }) }
                        DropdownMenu(modeMenu, { modeMenu = false }) { listOf("build", "plan").forEach { mode -> DropdownMenuItem(text = { Text(mode.replaceFirstChar { it.uppercase() }) }, onClick = { modeMenu = false; model.mode(mode) }) } } }
                    TextButton(onClick = { modelPicker = true }, modifier = Modifier.weight(1f)) {
                        Text(state.models.find { it.text("id") == state.selectedModel }?.text("name")?.ifBlank { state.selectedModel } ?: state.selectedModel.ifBlank { "Model" }, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    }
                    Box { IconButton(onClick = { policyMenu = true }) { Icon(Icons.Outlined.Security, "Tool approval mode") }
                        DropdownMenu(policyMenu, { policyMenu = false }) {
                            val forced = !state.policy.optBoolean("can_change", true) || state.policy.text("enforcement") in listOf("auto", "manual")
                            DropdownMenuItem(text = { Text(if (forced) "Admin requires ${state.policy.text("enforcement")}" else "Mode: ${state.policy.text("effective_mode", "manual")}") }, onClick = {}, enabled = false)
                            listOf("manual", "auto").forEach { mode -> DropdownMenuItem(enabled = !forced, text = { Text(mode.replaceFirstChar { it.uppercase() }) }, onClick = { policyMenu = false; model.approvalMode(mode) }) }
                        }
                    }
                    if (state.activeRun.isNotEmpty()) IconButton(onClick = { model.stop() }) { Icon(Icons.Outlined.StopCircle, "Stop current task") }
                    FilledIconButton(onClick = { model.send(draft) { draft = "" }; focus.clearFocus(); following = true }, enabled = !state.busy && state.uploads == 0 && (draft.isNotBlank() || state.attachments.isNotEmpty())) { Icon(Icons.Outlined.ArrowUpward, if (state.activeRun.isEmpty()) "Send message" else "Queue message") }
                }
            }
        }
    }
    if (modelPicker) ModelDialog(state, { model.selectModel(it); modelPicker = false }, { modelPicker = false })
    if (rename) AlertDialog(onDismissRequest = { rename = false }, title = { Text("Rename chat") }, text = { Field("Title", renameText, { renameText = it }) }, confirmButton = { TextButton(onClick = { model.action { it.call("v1/conversations/${chat.text("id")}", "PATCH", obj("title" to renameText)); model.openChat(chat.text("id")); model.refresh() }; rename = false }) { Text("Save") } }, dismissButton = { TextButton(onClick = { rename = false }) { Text("Cancel") } })
}

@Composable fun Working(state: UiState) {
    var now by remember { mutableLongStateOf(System.currentTimeMillis()) }
    LaunchedEffect(state.activeRun) { while (true) { delay(1000); now = System.currentTimeMillis() } }
    Row(verticalAlignment = Alignment.CenterVertically) {
        CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp)
        Text(if (state.reconnecting) "Reconnecting…" else state.activity.ifBlank { "Working" }, Modifier.weight(1f).padding(horizontal = 10.dp), style = MaterialTheme.typography.bodySmall)
        val seconds = ((now - state.startedAt) / 1000).coerceAtLeast(0)
        Text("${seconds / 60}m ${seconds % 60}s", style = MaterialTheme.typography.labelSmall)
    }
}

@Composable fun MessageCard(message: JSONObject, state: UiState, model: BurrowModel) {
    val clipboard = LocalClipboardManager.current
    var copied by remember { mutableStateOf(false) }; var sources by remember { mutableStateOf(false) }
    val isUser = message.text("role") == "user"
    var editing by remember { mutableStateOf(false) }; var edit by remember { mutableStateOf("") }
    Column(Modifier.fillMaxWidth().then(if (isUser) Modifier.background(MaterialTheme.colorScheme.surfaceVariant, RoundedCornerShape(18.dp)).padding(14.dp) else Modifier)) {
        if (isUser) Text(message.text("content")) else {
            val current = state.activeRun.isNotEmpty() && state.messages.lastOrNull()?.text("id") == message.text("id")
            val savedBoundary = message.rows("tool_calls").maxOfOrNull { it.optInt("progress_end", 0) } ?: 0
            val boundary = (if (current) state.progressBoundary else savedBoundary).coerceIn(0, message.text("content").length)
            if (boundary > 0) Markdown(message.text("content").take(boundary), MaterialTheme.colorScheme.secondary)
            Markdown(message.text("content").drop(boundary))
        }
        if (message.rows("sources").isNotEmpty()) {
            TextButton(onClick = { sources = !sources }) { Text("${message.rows("sources").size} sources") }
            if (sources) message.rows("sources").forEach { source -> Text(source.text("title", source.text("url", "Document")), Modifier.padding(vertical = 4.dp), style = MaterialTheme.typography.bodySmall) }
        }
        Row {
            IconButton(onClick = { clipboard.setText(AnnotatedString(message.text("content"))); copied = true }) { Icon(if (copied) Icons.Outlined.Check else Icons.Outlined.ContentCopy, if (copied) "Copied" else "Copy message", Modifier.size(19.dp)) }
            if (isUser) IconButton(onClick = { edit = message.text("content"); editing = true }, enabled = state.activeRun.isEmpty()) { Icon(Icons.Outlined.Edit, "Edit message", Modifier.size(19.dp)) }
            else IconButton(onClick = { model.action { it.call("v1/messages/${message.text("id")}/regenerate", "POST", obj("model" to state.selectedModel, "stream" to false), mapOf("Idempotency-Key" to java.util.UUID.randomUUID().toString())); model.openChat(state.chat!!.text("id")) } }, enabled = state.activeRun.isEmpty()) { Icon(Icons.Outlined.Refresh, "Regenerate reply", Modifier.size(19.dp)) }
            if (message.text("status") in listOf("failed", "cancelled")) Text(message.text("status"), Modifier.align(Alignment.CenterVertically), color = MaterialTheme.colorScheme.error)
        }
    }
    LaunchedEffect(copied) { if (copied) { delay(1800); copied = false } }
    if (editing) AlertDialog(onDismissRequest = { editing = false }, title = { Text("Edit message") }, text = { Field("Message", edit, { edit = it }, multiline = true) }, confirmButton = { TextButton(onClick = { model.action { it.call("v1/messages/${message.text("id")}/edit", "POST", obj("content" to edit, "model" to state.selectedModel, "stream" to false), mapOf("Idempotency-Key" to java.util.UUID.randomUUID().toString())); model.openChat(state.chat!!.text("id")) }; editing = false }) { Text("Send edit") } }, dismissButton = { TextButton(onClick = { editing = false }) { Text("Cancel") } })
}

@Composable fun ApprovalCard(approval: JSONObject, model: BurrowModel) {
    var answer by remember(approval.text("approval_id")) { mutableStateOf("") }
    val question = approval.text("tool") == "ask_user"
    OutlinedCard(Modifier.fillMaxWidth().padding(vertical = 4.dp)) {
        Column(Modifier.padding(12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text(if (question) "Burrow has a question" else "Approval needed", style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.primary)
            Text(approval.text("summary"), style = MaterialTheme.typography.bodyMedium)
            val arguments = approval.optJSONObject("arguments") ?: JSONObject()
            if (question) {
                arguments.rows("options").forEach { option -> TextButton(onClick = { answer = option.text("label") }) { Text(option.text("label")) } }
                Field("Your answer", answer, { answer = it }, multiline = true)
                Row { TextButton(onClick = { model.answer(approval, "skip") }) { Text("Skip") }; Button(onClick = { model.answer(approval, "answer", answer) }, enabled = answer.isNotBlank()) { Text("Send answer") } }
            } else {
                Text(arguments.toString(2), fontFamily = FontFamily.Monospace, style = MaterialTheme.typography.bodySmall)
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Button(onClick = { model.answer(approval, "approve") }) { Text("Approve") }
                    OutlinedButton(onClick = { model.answer(approval, "deny") }) { Text("Deny") }
                }
            }
        }
    }
}

@Composable fun ModelDialog(state: UiState, choose: (String) -> Unit, dismiss: () -> Unit) {
    var search by remember { mutableStateOf("") }
    AlertDialog(onDismissRequest = dismiss, title = { Text("Model and effort") }, text = {
        Column { Field("Search models", search, { search = it }); LazyColumn(Modifier.heightIn(max = 400.dp)) {
            state.models.filter { it.toString().contains(search, true) }.groupBy { it.text("group", "Models") }.forEach { (group, models) ->
                item { Text(group, Modifier.padding(top = 16.dp), style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.secondary) }
                items(models, key = { it.text("id") }) { item ->
                    TextButton(onClick = { choose(item.text("id")) }) { Text((if (state.selectedModel == item.text("id")) "✓ " else "") + item.text("name", item.text("id")) + item.text("effort").let { if (it.isBlank()) "" else " · $it" }) }
                }
            }
        } }
    }, confirmButton = { TextButton(onClick = dismiss) { Text("Done") } })
}
