package com.shinymewtwo.harness

import android.app.NotificationManager
import android.app.KeyguardManager
import android.content.Intent
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.test.platform.app.InstrumentationRegistry
import com.google.android.gms.tasks.Tasks
import com.google.firebase.messaging.FirebaseMessaging
import kotlinx.coroutines.runBlocking
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Assume.assumeTrue
import org.junit.Rule
import org.junit.Test
import java.io.File
import java.util.concurrent.TimeUnit

/** Opt-in, disposable account only. No credentials are compiled into the APK. */
class PhysicalReleaseTest {
    @get:Rule val compose = createEmptyComposeRule()

    @Test fun notificationOpensChatAndAccountDeletionRevokesSession() {
        assumeTrue(InstrumentationRegistry.getArguments().getString("physicalRelease") == "true")
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        check(context.packageName.endsWith(".debug"))
        check(!context.getSystemService(KeyguardManager::class.java).isKeyguardLocked) { "Unlock the test phone first" }
        check(Vault(context).load() == null) { "Use a signed-out debug installation" }
        val fixtureFile = File(context.filesDir, "physical-release.json")
        val fixture = JSONObject(fixtureFile.readText())
        check(fixture.getBoolean("disposable"))
        check(fixture.getString("email").startsWith("release-device-test-"))
        val ready = File(context.filesDir, "physical-release-ready.json")
        val manager = context.getSystemService(NotificationManager::class.java)
        // A notification changes the launch Intent, which ActivityScenario cannot track.
        val activity = InstrumentationRegistry.getInstrumentation().startActivitySync(
            Intent(context, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        var ownsTestSession = false
        try {
            compose.waitUntil(10000) { compose.onAllNodesWithText("Server address").fetchSemanticsNodes().isNotEmpty() }
            compose.onNodeWithText("Server address").performTextInput(fixture.getString("server"))
            compose.onNodeWithText("Email").performTextInput(fixture.getString("email"))
            compose.onNodeWithText("Password").performTextInput(fixture.getString("password"))
            compose.onNodeWithText("Sign in", useUnmergedTree = true).performScrollTo().performClick()
            compose.waitUntil(30000) { compose.onAllNodesWithText("Before using AI").fetchSemanticsNodes().isNotEmpty() }
            compose.waitUntil(30000) { compose.onAllNodes(hasText("Allow AI processing") and isEnabled()).fetchSemanticsNodes().isNotEmpty() }
            compose.onNodeWithText("Allow AI processing").performScrollTo().performClick()
            compose.waitUntil(30000) { compose.onAllNodesWithText(fixture.getString("title")).fetchSemanticsNodes().isNotEmpty() }
            val saved = requireNotNull(Vault(context).load())
            val api = Api(saved)
            val owner = runBlocking { api.call("v1/me").getJSONObject("user").getString("id") }
            check(owner == fixture.getString("owner"))
            ownsTestSession = true
            compose.waitUntil(10000) { context.getSharedPreferences("push", 0).getString("owner", null) == owner }
            val token = Tasks.await(FirebaseMessaging.getInstance().token, 45, TimeUnit.SECONDS)
            context.startActivity(Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_HOME).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
            ready.writeText(obj("token" to token, "package" to context.packageName, "owner" to owner, "conversation" to fixture.getString("conversation")).toString())
            val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(90)
            while (manager.activeNotifications.isEmpty() && System.nanoTime() < deadline) Thread.sleep(250)
            val notice = manager.activeNotifications.single().notification
            assertEquals("Burrow", notice.extras.getString("android.title"))
            // Dispatch the actual notification PendingIntent through Android, not the route parser.
            requireNotNull(notice.contentIntent).send()
            compose.waitUntil(15000) { runCatching { compose.onNodeWithText(fixture.getString("title")).isDisplayed() }.getOrDefault(false) }
            compose.onNodeWithText(fixture.getString("title")).assertIsDisplayed()
            compose.onNodeWithContentDescription("Chat actions").assertExists()
            compose.onNodeWithContentDescription("Settings", useUnmergedTree = true).performClick()
            compose.onNodeWithText("Delete account").performScrollTo().performClick()
            compose.onNodeWithText("Permanently delete your account?").assertExists()
            compose.onNodeWithText("Cancel").performClick()
            assertEquals(owner, runBlocking { api.call("v1/me").getJSONObject("user").getString("id") })
            compose.onNodeWithText("Delete account").performScrollTo().performClick()
            compose.onNodeWithText("Confirm your identity").performTextInput(fixture.getString("password"))
            compose.onNode(hasText("Delete account") and hasAnyAncestor(isDialog())).performClick()
            compose.waitUntil(30000) { compose.onAllNodesWithText("Server address").fetchSemanticsNodes().isNotEmpty() }
            assertNull(Vault(context).load())
            assertTrue(manager.activeNotifications.isEmpty())
            assertNull(Push.route.value)
            try {
                runBlocking { api.call("v1/me") }
                fail("Deleted account's saved session must be rejected")
            } catch (error: ApiException) { assertEquals(401, error.status) }
        } finally {
            InstrumentationRegistry.getInstrumentation().runOnMainSync { activity.finish() }
            if (ownsTestSession) { Push.clear(context); Vault(context).clear() }
            fixtureFile.delete()
            ready.delete()
        }
    }
}
