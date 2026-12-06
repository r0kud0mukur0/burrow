package com.example.harness

import android.app.Application
import android.net.Uri
import android.provider.OpenableColumns
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import org.json.JSONObject
import java.util.UUID
import java.io.IOException

data class UiState(
    val ready: Boolean = false, val user: JSONObject? = null, val busy: Boolean = false, val error: String? = null,
    val aiConsentAccepted: Boolean = false, val aiServices: List<String> = emptyList(), val modelsLoaded: Boolean = false,
    val chats: List<JSONObject> = emptyList(), val projects: List<JSONObject> = emptyList(), val models: List<JSONObject> = emptyList(),
    val runs: Map<String,String> = emptyMap(), val approvals: List<JSONObject> = emptyList(), val inbox: List<JSONObject> = emptyList(),
    val chat: JSONObject? = null, val messages: List<JSONObject> = emptyList(), val queue: List<JSONObject> = emptyList(),
    val attachments: List<JSONObject> = emptyList(), val selectedModel: String = "", val mode: String = "build",
    val thinking: String = "", val activity: String = "", val reconnecting: Boolean = false,
    val policy: JSONObject = JSONObject(), val activeRun: String = "", val startedAt: Long = 0,
    val nextChats: String = "", val progressBoundary: Int = 0, val uploads: Int = 0, val showArchived: Boolean = false
)

class BurrowModel(application: Application): AndroidViewModel(application) {
    private val vault = Vault(application)
    private val consentPrefs = application.getSharedPreferences("ai-consent", android.content.Context.MODE_PRIVATE)
    private fun aiScope(services: List<String>) = AIConsent.scope(api?.credentials?.server.orEmpty(), mutable.value.user?.text("id").orEmpty(), services)
    fun acceptAIConsent() {
        val current = mutable.value
        if (current.user == null || !current.modelsLoaded || current.aiServices.isEmpty()) return
        consentPrefs.edit().putString("scope", aiScope(current.aiServices)).apply()
        mutable.update { it.copy(aiConsentAccepted = true) }
    }
    private val mutable = MutableStateFlow(UiState())
    val state = mutable.asStateFlow()
    var api: Api? = null
        private set
    private var accountJob: Job? = null
    private var runJob: Job? = null
    private var suspendedJob: Job? = null
    private var generation = 0
    private var chatListVersion = 0
    private var sequence = 0
    private var assistantId = ""
    private var pendingSend: Pair<String,String>? = null
    init {
        viewModelScope.launch {
            try { vault.load()?.let { api = Api(it); loadAccount(); observeAccount() } }
            catch (e: Exception) { report(e) }
            mutable.update { it.copy(ready = true) }
        }
    }
    fun clearError() { mutable.update { it.copy(error = null) } }
    private fun report(e: Exception) {
        if (e is CancellationException) throw e
        if (e is ApiException && e.status == 401) {
            vault.clear(); Push.clear(getApplication()); api = null; generation++
            mutable.value = UiState(ready = true, error = "Your session expired. Sign in again.")
            accountJob?.cancel(); runJob?.cancel()
            return
        }
        mutable.update { it.copy(error = e.message ?: "Could not connect. Try again.") }
    }
    fun action(block: suspend (Api) -> Unit) = viewModelScope.launch {
        val client = api ?: return@launch
        try { block(client) } catch (e: Exception) { report(e) }
    }
    fun login(server: String, email: String, password: String, accessId: String, accessSecret: String, local: Boolean, invite: String = "", name: String = "") {
        if (mutable.value.busy) return
        mutable.update { it.copy(busy = true, error = null) }
        viewModelScope.launch {
            try {
                val credentials = Credentials(ServerAddress.normalize(server, local), accessId = accessId.trim(), accessSecret = accessSecret, allowLocalHttp = local)
                val client = Api(credentials)
                val body = obj("email" to email.trim(), "password" to password, "device_name" to "Burrow Android")
                if (invite.isNotBlank()) { body.put("invite", invite.trim()); body.put("name", name.trim()) }
                val grant = client.call(if (invite.isBlank()) "v1/auth/login" else "v1/auth/register", "POST", body)
                val saved = credentials.copy(token = grant.getString("token"))
                withContext(Dispatchers.IO) { vault.save(saved) }
                api = Api(saved)
                mutable.update { it.copy(user = grant.getJSONObject("user")) }
                loadAccount(); observeAccount()
            } catch (e: Exception) { report(e) }
            finally { mutable.update { it.copy(busy = false, ready = true) } }
        }
    }
    private suspend fun loadAccount() {
        val client = api ?: return
        val me = client.call("v1/me")
        mutable.update { it.copy(user = me.getJSONObject("user")) }
        registerPush()
        if (!me.getJSONObject("user").optBoolean("must_change_password")) refreshAll()
    }
    fun registerPush() = action { client -> Push.register(getApplication(), client, mutable.value.user?.text("id").orEmpty()) }
    fun refresh() = action { refreshAll() }
    fun showArchived(value: Boolean) {
        chatListVersion++
        mutable.update { it.copy(showArchived = value, chats = emptyList(), nextChats = "") }
        refresh()
    }
    fun archiveChat(chat: JSONObject) = action { client ->
        val id = chat.text("id")
        client.call("v1/conversations/$id", "PATCH", obj("archived" to !chat.optBoolean("archived")))
        if (api !== client) return@action
        if (mutable.value.chat?.text("id") == id) closeChat()
        refreshAll()
    }
    private suspend fun refreshAll() = coroutineScope {
        val client = api ?: return@coroutineScope
        val version = ++chatListVersion
        val archived = mutable.value.showArchived
        val chats = async { client.call("v1/conversations?limit=100&archived=$archived") }
        val projects = async { client.call("v1/projects?limit=200") }
        val models = async { client.call("v1/models") }
        val approvals = async { client.call("v1/approvals") }
        val inbox = async { client.call("v1/inbox") }
        val chatId = mutable.value.chat?.text("id")
        val policy = async { client.call(if (chatId == null) "v1/me/tool-approvals" else "v1/conversations/$chatId/tool-approvals") }
        val c = chats.await(); val p = projects.await(); val m = models.await(); val a = approvals.await(); val i = inbox.await(); val pol = policy.await()
        if (api !== client || version != chatListVersion) return@coroutineScope
        val services = m.rows().map { model ->
            listOf(model.text("group"), model.text("provider")).filter { it.isNotBlank() }.joinToString(" / ").ifEmpty { model.text("id") }
        }.distinct().sorted()
        mutable.update { it.copy(chats = c.rows(), projects = p.rows(), models = m.rows(), approvals = a.rows(), inbox = i.rows(),
            aiServices = services, modelsLoaded = true, aiConsentAccepted = consentPrefs.getString("scope", null) == aiScope(services),
            policy = if (it.chat?.text("id") == chatId) pol else it.policy, nextChats = c.text("next_before"), selectedModel = it.selectedModel.ifBlank { m.text("default") }) }
    }
    fun moreChats() = action { client ->
        val cursor = mutable.value.nextChats
        val version = chatListVersion
        val archived = mutable.value.showArchived
        if (cursor.isNotEmpty()) {
            val result = client.call("v1/conversations?limit=100&archived=$archived&before=${Uri.encode(cursor)}")
            if (api !== client || version != chatListVersion || mutable.value.nextChats != cursor) return@action
            mutable.update { it.copy(chats = (it.chats + result.rows()).distinctBy { chat -> chat.text("id") }, nextChats = result.text("next_before")) }
        }
    }
    fun foreground(active: Boolean) {
        suspendedJob?.cancel()
        if (active) {
            if (api != null && mutable.value.user != null) {
                observeAccount()
                val run = mutable.value.activeRun
                if (run.isNotBlank() && runJob?.isActive != true) observeRun(run, resume = true)
                refresh()
            }
        } else suspendedJob = viewModelScope.launch { delay(20_000); accountJob?.cancel(); runJob?.cancel() }
    }
    private fun observeAccount() {
        if (accountJob?.isActive == true) return
        val client = api ?: return
        accountJob = viewModelScope.launch {
            var wait = 1_000L
            while (isActive) {
                try {
                    client.stream("v1/events") { event ->
                        withContext(Dispatchers.Main.immediate) {
                            val d = event.data
                            when (event.name) {
                                "hello" -> mutable.update { it.copy(runs = d.rows("active_runs").associate { r -> r.text("run_id") to r.text("conversation_id") }, approvals = d.rows("approvals")) }
                                "run.started" -> mutable.update { it.copy(runs = it.runs + (d.text("run_id") to d.text("conversation_id"))) }
                                "run.ended" -> { mutable.update { it.copy(runs = it.runs - d.text("run_id")) }; refresh() }
                                "approval.requested" -> mutable.update { it.copy(approvals = (it.approvals + d).distinctBy { a -> a.text("approval_id") }) }
                                "approval.resolved" -> mutable.update { it.copy(approvals = it.approvals.filter { a -> a.text("approval_id") != d.text("approval_id") }) }
                                "conversation.updated", "resync", "project.updated" -> refresh()
                                "tool_policy.updated" -> refresh()
                            }
                            if (event.name == "hello" || event.name == "run.started") {
                                val chat = mutable.value.chat?.text("id")
                                val run = mutable.value.runs.entries.firstOrNull { it.value == chat }?.key
                                if (run != null && runJob?.isActive != true && !mutable.value.busy) observeRun(run)
                            }
                            wait = 1_000
                        }
                    }
                } catch (e: CancellationException) { throw e }
                catch (_: IOException) { /* The saved run remains authoritative while offline. */ }
                catch (e: Exception) { report(e) }
                delay(wait); wait = (wait * 2).coerceAtMost(15_000)
            }
        }
    }
    fun openChat(id: String) {
        val token = ++generation
        runJob?.cancel(); sequence = 0; assistantId = ""; pendingSend = null
        mutable.update { it.copy(chat = obj("id" to id, "title" to "Loading chat…"), messages = emptyList(), queue = emptyList(), attachments = emptyList(), thinking = "", activeRun = "", activity = "", busy = true, error = null, progressBoundary = 0) }
        action { client ->
            try {
                val detail = client.call("v1/conversations/$id")
                val mode = client.call("v1/conversations/$id/mode")
                val policy = client.call("v1/conversations/$id/tool-approvals")
                if (token != generation) return@action
                val chat = detail.getJSONObject("conversation")
                val run = detail.text("active_run_id")
                mutable.update { it.copy(chat = chat, messages = detail.rows("messages"), queue = detail.rows("queued_messages"), selectedModel = chat.text("model"), mode = mode.text("mode", "build"), policy = policy, activeRun = run, busy = false) }
                if (run.isNotBlank()) observeRun(run)
            } finally { if (token == generation) mutable.update { it.copy(busy = false) } }
        }
    }
    fun closeChat() { generation++; runJob?.cancel(); mutable.update { it.copy(chat = null, activeRun = "", thinking = "", activity = "", messages = emptyList(), attachments = emptyList()) } }
    fun newChat(projectId: String? = null) = action { client ->
        val chat = client.call("v1/conversations", "POST", obj("model" to mutable.value.selectedModel.ifBlank { null }, "project_id" to projectId))
        openChat(chat.getString("id")); refresh()
    }
    fun selectModel(model: String) { mutable.update { it.copy(selectedModel = model) } }
    fun mode(value: String) = action { client ->
        val id = mutable.value.chat?.text("id") ?: return@action
        val result = client.call("v1/conversations/$id/mode", "PUT", obj("mode" to value))
        mutable.update { it.copy(mode = result.text("mode", value)) }
    }
    fun approvalMode(value: String) = action { client ->
        val id = mutable.value.chat?.text("id") ?: return@action
        val result = client.call("v1/conversations/$id/tool-approvals", "PUT", obj("mode" to value))
        mutable.update { it.copy(policy = result) }
    }
    fun send(text: String, accepted: () -> Unit) {
        if (mutable.value.busy || mutable.value.uploads > 0 || (text.isBlank() && mutable.value.attachments.isEmpty())) return
        val id = mutable.value.chat?.text("id") ?: return
        val token = generation
        val attachments = mutable.value.attachments
        val fingerprint = "$id|$text|${attachments.json()}|${mutable.value.selectedModel}"
        val key = pendingSend?.takeIf { it.first == fingerprint }?.second ?: UUID.randomUUID().toString().also { pendingSend = fingerprint to it }
        mutable.update { it.copy(busy = true, error = null) }
        action { client ->
            try {
                val result = client.call("v1/conversations/$id/messages", "POST", obj("content" to text, "model" to mutable.value.selectedModel.ifBlank { null }, "stream" to false, "queue_if_busy" to true, "attachments" to attachments.json()), mapOf("Idempotency-Key" to key))
                if (token != generation) return@action
                pendingSend = null; accepted()
                mutable.update { it.copy(attachments = emptyList()) }
                if (result.optBoolean("queued")) {
                    result.optJSONObject("queued_message")?.let { q -> mutable.update { it.copy(queue = (it.queue + q).distinctBy { item -> item.text("id") }) } }
                } else openChat(id)
            } finally { if (token == generation) mutable.update { it.copy(busy = false) } }
        }
    }
    private fun observeRun(run: String, resume: Boolean = false) {
        runJob?.cancel()
        val token = generation
        val client = api ?: return
        if (!resume) { sequence = 0; assistantId = "" }
        mutable.update { it.copy(activeRun = run, startedAt = if (resume) it.startedAt else System.currentTimeMillis(), activity = "Working") }
        runJob = viewModelScope.launch {
            var wait = 1_000L; var ended = false
            while (isActive && !ended && token == generation) {
                try {
                    client.stream("v1/runs/$run/events", sequence) { event ->
                        withContext(Dispatchers.Main.immediate) {
                            if (token == generation && (event.sequence == 0 || event.sequence > sequence)) {
                                applyEvent(event)
                                sequence = maxOf(sequence, event.sequence)
                                ended = event.name == "run.ended"
                                wait = 1_000
                            }
                        }
                    }
                } catch (e: CancellationException) { throw e }
                catch (e: ApiException) { if (e.status in listOf(401,403,404)) { report(e); mutable.update { it.copy(activeRun = "", activity = "", reconnecting = false) }; break } }
                catch (_: IOException) { }
                catch (e: Exception) { report(e); break }
                if (!ended) { delay(wait); mutable.update { it.copy(reconnecting = true) }; wait = (wait * 2).coerceAtMost(15_000) }
            }
            if (ended && token == generation) {
                val id = mutable.value.chat?.text("id") ?: return@launch
                try {
                    val detail = client.call("v1/conversations/$id")
                    if (token == generation) mutable.update { it.copy(messages = detail.rows("messages"), chat = detail.getJSONObject("conversation"), queue = detail.rows("queued_messages"), activeRun = "", thinking = "", activity = "", reconnecting = false) }
                } catch (e: Exception) { report(e) }
                refresh()
            }
        }
    }
    private fun replaceMessage(message: JSONObject) { mutable.update { s -> s.copy(messages = if (s.messages.any { it.text("id") == message.text("id") }) s.messages.map { if (it.text("id") == message.text("id")) message else it } else s.messages + message) } }
    private fun applyEvent(event: StreamEvent) {
        val d = event.data
        mutable.update { it.copy(reconnecting = false) }
        when (event.name) {
            "message.created" -> {
                assistantId = d.text("assistant_message_id")
                d.optJSONObject("user_message")?.let(::replaceMessage)
                replaceMessage(obj("id" to assistantId, "role" to "assistant", "content" to "", "status" to "running"))
            }
            "message.delta" -> {
                val current = mutable.value.messages.find { it.text("id") == assistantId } ?: obj("id" to assistantId, "role" to "assistant")
                replaceMessage(JSONObject(current.toString()).put("content", current.text("content") + d.text("text")))
            }
            "message.snapshot" -> d.optJSONObject("message")?.let { assistantId = it.text("id"); replaceMessage(it) }
            "thinking.delta" -> mutable.update { it.copy(thinking = (it.thinking + d.text("text")).takeLast(12_000)) }
            "tool.started" -> mutable.update { s -> s.copy(activity = "Using ${d.text("name")}", progressBoundary = s.messages.find { it.text("id") == assistantId }?.text("content")?.length ?: 0) }
            "tool.completed" -> mutable.update { it.copy(activity = "Working") }
            "run.retrying" -> mutable.update { it.copy(activity = "Retrying the model") }
            "run.model_changed" -> mutable.update { it.copy(activity = "Continuing with ${d.text("model")}") }
            "subagent.started" -> mutable.update { it.copy(activity = "Subagent: ${d.text("goal")}") }
            "approval.requested" -> mutable.update { it.copy(activity = "Waiting for you", approvals = (it.approvals + d).distinctBy { a -> a.text("approval_id") }) }
            "approval.resolved" -> mutable.update { it.copy(approvals = it.approvals.filter { a -> a.text("approval_id") != d.text("approval_id") }) }
            "message.queued" -> d.optJSONObject("queued_message")?.let { q -> mutable.update { it.copy(queue = (it.queue + q).distinctBy { a -> a.text("id") }) } }
            "messages.steered" -> { d.rows("messages").forEach(::replaceMessage); val ids = d.optJSONArray("queue_ids"); mutable.update { it.copy(queue = it.queue.filter { q -> (0 until (ids?.length() ?: 0)).none { n -> ids?.optString(n) == q.text("id") } }) } }
            "title.updated" -> mutable.update { it.copy(chat = it.chat?.let { c -> JSONObject(c.toString()).put("title", d.text("title")) }) }
            "run.failed" -> mutable.update { it.copy(error = d.text("message", "This run failed.")) }
            "run.ended" -> mutable.update { it.copy(thinking = "", activeRun = "", activity = "") }
        }
    }
    fun stop() = action { client -> mutable.value.activeRun.takeIf { it.isNotEmpty() }?.let { client.call("v1/runs/$it/cancel", "POST") } }
    fun answer(approval: JSONObject, decision: String, answer: String? = null) = action { client ->
        client.call("v1/runs/${approval.text("run_id")}/approvals/${approval.text("approval_id")}", "POST", obj("decision" to decision, "answer" to answer))
        mutable.update { it.copy(approvals = it.approvals.filter { a -> a.text("approval_id") != approval.text("approval_id") }) }
    }
    fun removeQueue(id: String) = action { client -> client.call("v1/conversations/${mutable.value.chat!!.text("id")}/queue/$id", "DELETE"); mutable.update { it.copy(queue = it.queue.filter { q -> q.text("id") != id }) } }
    fun sendQueueNow() = action { client -> client.call("v1/conversations/${mutable.value.chat!!.text("id")}/queue/resume", "POST") }
    fun upload(uri: Uri) = action { client ->
        val resolver = getApplication<Application>().contentResolver
        val token = generation
        mutable.update { it.copy(uploads = it.uploads + 1) }
        try {
        val name = resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { cursor -> if (cursor.moveToFirst()) cursor.getString(0) else null } ?: "Attachment"
        val bytes = withContext(Dispatchers.IO) {
            resolver.openInputStream(uri)?.use { input ->
                val output = java.io.ByteArrayOutputStream()
                val buffer = ByteArray(8192)
                while (true) {
                    val count = input.read(buffer)
                    if (count < 0) break
                    require(output.size() + count <= 25 * 1024 * 1024) { "Attachments must be 25 MB or smaller." }
                    output.write(buffer, 0, count)
                }
                output.toByteArray()
            } ?: error("Could not read this file.")
        }
        val file = client.upload(name, resolver.getType(uri) ?: "application/octet-stream", bytes)
        if (token == generation) mutable.update { it.copy(attachments = it.attachments + obj("type" to "file", "id" to file.getString("id"), "name" to name)) }
        } finally { mutable.update { it.copy(uploads = (it.uploads - 1).coerceAtLeast(0)) } }
    }
    fun removeAttachment(id: String) { mutable.update { it.copy(attachments = it.attachments.filter { a -> a.text("id") != id }) } }
    fun logout() = action { client ->
        if (BuildConfig.PUSH_CONFIGURED) Push.unregister(getApplication(), client)
        client.call("v1/auth/logout", "POST")
        accountJob?.cancel(); runJob?.cancel(); suspendedJob?.cancel(); generation++
        withContext(Dispatchers.IO) { vault.clear() }; Push.clear(getApplication()); api = null; mutable.value = UiState(ready = true)
    }
    fun deleteAccount(confirmation: String) = action { client ->
        client.call("v1/me", "DELETE", obj("password" to confirmation, "confirm_email" to confirmation))
        accountJob?.cancel(); runJob?.cancel(); suspendedJob?.cancel(); generation++
        withContext(Dispatchers.IO) { vault.clear() }; Push.clear(getApplication()); api = null; mutable.value = UiState(ready = true)
    }
    fun password(current: String, new: String) = action { client -> client.call("v1/me/password", "POST", obj("current" to current, "new" to new)); loadAccount(); observeAccount() }
}
