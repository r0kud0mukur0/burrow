package com.example.harness

import android.app.Application
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.test.core.app.ApplicationProvider
import okhttp3.mockwebserver.*
import org.junit.After
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.Assert.*
import org.json.JSONObject
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.TimeUnit

class ChatFlowTest {
    @get:Rule val compose = createComposeRule()
    private lateinit var server: MockWebServer
    private lateinit var model: BurrowModel
    private val modelStore = androidx.lifecycle.ViewModelStore()
    private val sent = CopyOnWriteArrayList<JSONObject>()
    private val decisions = CopyOnWriteArrayList<JSONObject>()
    @Volatile private var running = false
    private val chat = obj("id" to "chat-1", "title" to "Platform implementation", "model" to "gemini-test", "project_id" to "project-1")
    private val user = obj("id" to "user-1", "email" to "tester@example.test", "name" to "Tester", "role" to "user")
    private val question = obj("approval_id" to "approval-1", "run_id" to "run-1", "conversation_id" to "chat-1", "tool" to "ask_user", "summary" to "Which environment should I use?", "arguments" to obj("options" to listOf(obj("label" to "Testing"), obj("label" to "Production")).json()))
    private fun json(body: JSONObject) = MockResponse().setHeader("Content-Type", "application/json").setBody(body.toString())
    @Before fun prepare() {
        val context = ApplicationProvider.getApplicationContext<Application>()
        Vault(context).clear()
        context.getSharedPreferences("ai-consent", android.content.Context.MODE_PRIVATE).edit().clear().commit()
        server = MockWebServer()
        server.dispatcher = object: Dispatcher() {
            override fun dispatch(request: RecordedRequest): MockResponse {
                val path = request.path!!.substringBefore('?')
                return when {
                    path == "/v1/auth/login" -> json(obj("token" to "test-session", "user" to user))
                    path == "/v1/me" -> json(obj("user" to user))
                    path == "/v1/conversations" -> json(obj("data" to (if ((request.requestUrl?.queryParameter("archived") == "true") == chat.optBoolean("archived")) listOf(chat) else emptyList()).json()))
                    path == "/v1/conversations/chat-1" && request.method == "PATCH" -> { chat.put("archived", JSONObject(request.body.readUtf8()).getBoolean("archived")); json(chat) }
                    path == "/v1/projects" -> json(obj("data" to listOf(obj("id" to "project-1", "name" to "Boardsemble", "kind" to "sandbox")).json()))
                    path == "/v1/models" -> json(obj("data" to listOf(obj("id" to "gemini-test", "name" to "Gemini", "group" to "Test models")).json(), "default" to "gemini-test"))
                    path == "/v1/inbox" || path == "/v1/approvals" -> json(obj("data" to emptyList<JSONObject>().json()))
                    path.endsWith("tool-approvals") -> json(obj("mode" to "manual", "effective_mode" to "manual", "enforcement" to "user_choice", "can_change" to true))
                    path == "/v1/conversations/chat-1/mode" -> json(obj("mode" to "build"))
                    path == "/v1/conversations/chat-1" -> json(obj("conversation" to chat, "messages" to emptyList<JSONObject>().json(), "active_run_id" to if (running) "run-1" else null))
                    path == "/v1/conversations/chat-1/messages" -> {
                        sent.add(JSONObject(request.body.readUtf8()))
                        if (!running) { running = true; json(obj("run_id" to "run-1")) }
                        else json(obj("queued" to true, "queued_message" to obj("id" to "queue-1", "content" to "Also check tests", "status" to "pending")))
                    }
                    path == "/v1/runs/run-1/approvals/approval-1" -> { decisions.add(JSONObject(request.body.readUtf8())); json(obj("ok" to true)) }
                    path == "/v1/runs/run-1/events" -> {
                        val events = listOf(
                            "message.created" to obj("run_id" to "run-1", "assistant_message_id" to "assistant-1"),
                            "message.delta" to obj("text" to "I am inspecting the project."),
                            "tool.started" to obj("id" to "tool-1", "name" to "read_file"),
                            "approval.requested" to question
                        ).mapIndexed { index, (name, data) -> "id: ${index+1}\nevent: $name\ndata: $data\n\n" }.joinToString("")
                        MockResponse().setHeader("Content-Type", "text/event-stream").setBody(events + ": keepalive\n\n".repeat(10000)).throttleBody(events.length.toLong(), 1, TimeUnit.SECONDS)
                    }
                    path == "/v1/events" -> MockResponse().setHeader("Content-Type", "text/event-stream").setBody("event: hello\ndata: {\"active_runs\":[],\"approvals\":[]}\n\n" + ": keepalive\n\n".repeat(10000)).throttleBody(100, 1, TimeUnit.SECONDS)
                    else -> MockResponse().setResponseCode(404).setBody("{\"error\":{\"message\":\"Unexpected fixture request: $path\"}}")
                }
            }
        }
        server.start()
        model = BurrowModel(context)
        modelStore.put("fixture", model)
    }
    @After fun cleanup() {
        compose.runOnIdle { modelStore.clear() }
        // Close long-lived test streams without cancelling real server tasks.
        server.shutdown()
        Vault(ApplicationProvider.getApplicationContext()).clear()
    }
    private fun login() {
        compose.setContent { BurrowTheme { BurrowApp(model) } }
        compose.waitUntil(5000) { compose.onAllNodesWithText("Server address").fetchSemanticsNodes().isNotEmpty() }
        compose.onNodeWithText("Server address").performTextInput(server.url("/").newBuilder().host("127.0.0.1").build().toString())
        compose.onNodeWithText("Email").performTextInput("tester@example.test")
        compose.onNodeWithText("Password").performTextInput("test-password")
        compose.onNodeWithText("Connection options").performScrollTo().performClick()
        compose.onNode(isToggleable()).performScrollTo().performClick()
        compose.onNodeWithText("Sign in", useUnmergedTree = true).performScrollTo().performClick()
        compose.waitUntil(10000) { model.state.value.modelsLoaded }
        compose.onNodeWithText("Before using AI").assertExists()
        compose.onNodeWithText("Platform implementation").assertDoesNotExist()
        assertTrue(sent.isEmpty())
        compose.onNodeWithText("Allow AI processing").performScrollTo().performClick()
        compose.waitUntil(10000) { compose.onAllNodesWithText("Platform implementation").fetchSemanticsNodes().isNotEmpty() }
    }
    @Test fun archiveFromListAndRestoreFromChat() {
        login()
        compose.onNodeWithContentDescription("Actions for Platform implementation").performClick()
        compose.onNodeWithText("Archive chat").performClick()
        compose.waitUntil(5000) { model.state.value.chats.isEmpty() }
        compose.onNodeWithContentDescription("Show archived chats").performClick()
        compose.waitUntil(5000) { model.state.value.chats.size == 1 }
        compose.onNodeWithText("Platform implementation").performClick()
        compose.waitUntil(5000) { model.state.value.chat?.optBoolean("archived") == true }
        compose.onNodeWithContentDescription("Chat actions").performClick()
        compose.onNodeWithText("Restore chat").performClick()
        compose.waitUntil(5000) { model.state.value.chat == null && model.state.value.chats.isEmpty() }
        compose.onNodeWithContentDescription("Show archived chats").performClick()
        compose.waitUntil(5000) { model.state.value.chats.size == 1 }
        assertFalse(model.state.value.chats.single().optBoolean("archived"))
    }
    @Test fun nativeLoginStreamingQueueAndQuestionUseTheExistingModel() {
        login()
        compose.onNodeWithText("Platform implementation").performClick()
        compose.waitUntil(5000) { compose.onAllNodesWithText("Message Burrow").fetchSemanticsNodes().isNotEmpty() }
        compose.onNodeWithText("Message Burrow").performTextInput("Inspect this project")
        compose.onNodeWithContentDescription("Send message").performClick()
        compose.waitUntil(10000) { compose.onAllNodesWithText("Burrow has a question").fetchSemanticsNodes().isNotEmpty() }
        compose.onNodeWithText("Message Burrow").performTextInput("Also check tests")
        compose.onNodeWithContentDescription("Queue message").performClick()
        compose.waitUntil(5000) { compose.onAllNodesWithText("1 queued").fetchSemanticsNodes().isNotEmpty() }
        compose.onNodeWithText("Send now").assertExists()
        val instrumentation = androidx.test.platform.app.InstrumentationRegistry.getInstrumentation()
        instrumentation.uiAutomation.takeScreenshot().let { bitmap ->
            java.io.File(instrumentation.targetContext.getExternalFilesDir(null), "chat-queue.png").outputStream().use { bitmap.compress(android.graphics.Bitmap.CompressFormat.PNG, 100, it) }
            bitmap.recycle()
        }
        compose.onNodeWithText("Your answer").performScrollTo().performTextInput("Testing only")
        compose.onNodeWithText("Send answer").performScrollTo().assertIsEnabled().assertIsDisplayed()
        instrumentation.uiAutomation.takeScreenshot().let { bitmap ->
            java.io.File(instrumentation.targetContext.getExternalFilesDir(null), "answer-button.png").outputStream().use { bitmap.compress(android.graphics.Bitmap.CompressFormat.PNG, 100, it) }
            bitmap.recycle()
        }
        compose.onNodeWithText("Send answer").performClick()
        compose.waitUntil(5000) { decisions.size == 1 }
        assertEquals("answer", decisions.single().getString("decision"))
        assertEquals("Testing only", decisions.single().getString("answer"))
        assertEquals(2, sent.size)
        assertTrue(sent.all { it.getString("model") == "gemini-test" })
        assertTrue(sent.all { it.getBoolean("queue_if_busy") })
        assertEquals("Inspect this project", sent[0].getString("content"))
    }
}
