package com.example.harness

import android.app.NotificationManager
import androidx.test.platform.app.InstrumentationRegistry
import com.google.android.gms.tasks.Tasks
import com.google.firebase.messaging.FirebaseMessaging
import org.junit.Assert.*
import org.junit.Assume.assumeTrue
import org.junit.Test
import java.io.File
import java.util.concurrent.TimeUnit

/** Opt-in delivery check on a disposable emulator; never run against a user's session. */
class LivePushTest {
    @Test fun cloudDeliveryAndAccountIsolation() {
        assumeTrue(InstrumentationRegistry.getArguments().getString("livePush") == "true")
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        check(BuildConfig.PUSH_CONFIGURED && Push.configured(context))
        check(Vault(context).load() == null) { "Use a signed-out test emulator" }
        val ready = File(context.filesDir, "live-push-ready.json")
        val notifications = context.getSystemService(NotificationManager::class.java)
        val owner = "firebase-emulator-test"
        val payload = mapOf("owner_id" to owner, "conversation_id" to "test-chat", "inbox_id" to "test-delivery")
        try {
            Push.clear(context)
            Vault(context).save(Credentials("https://example.invalid", "synthetic-test-session"))
            context.getSharedPreferences("push", 0).edit().putString("owner", owner).commit()
            val token = Tasks.await(FirebaseMessaging.getInstance().token, 45, TimeUnit.SECONDS)
            ready.writeText(obj("token" to token, "package" to context.packageName, "owner" to owner).toString())
            val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(90)
            while (notifications.activeNotifications.isEmpty() && System.nanoTime() < deadline) Thread.sleep(250)
            val received = notifications.activeNotifications
            assertEquals("Real FCM delivery should display one notification", 1, received.size)
            assertEquals("Burrow", received.single().notification.extras.getString("android.title"))
            assertNotNull("Notification must include its chat-opening action", received.single().notification.contentIntent)
            Push.receiveIntent(android.content.Intent().putExtra("burrow_owner", owner).putExtra("burrow_conversation", "test-chat"))
            assertEquals(PushRoute(owner, "test-chat"), Push.route.value)
            notifications.cancelAll()
            Thread.sleep(250)
            Push.show(context, payload + ("owner_id" to "another-account"))
            assertTrue("Wrong-account notifications must be suppressed", notifications.activeNotifications.isEmpty())
            Push.clear(context)
            Vault(context).clear()
            Push.show(context, payload)
            assertTrue("Signed-out notifications must be suppressed", notifications.activeNotifications.isEmpty())
        } finally {
            ready.delete()
            Push.clear(context)
            Vault(context).clear()
        }
    }
}
