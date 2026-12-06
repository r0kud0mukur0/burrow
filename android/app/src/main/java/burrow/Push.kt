package com.example.harness

import android.Manifest
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import com.google.firebase.messaging.FirebaseMessaging
import com.google.firebase.messaging.FirebaseMessagingService
import com.google.firebase.messaging.RemoteMessage
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.MutableStateFlow
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException

data class PushRoute(val owner: String, val conversation: String)
object Push {
    val route = MutableStateFlow<PushRoute?>(null)
    private const val CHANNEL = "burrow-actions"
    fun configured(context: Context) = BuildConfig.PUSH_CONFIGURED &&
        (Build.VERSION.SDK_INT < 33 || ContextCompat.checkSelfPermission(context, Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED)
    private suspend fun token(): String = suspendCancellableCoroutine { result ->
        FirebaseMessaging.getInstance().token.addOnSuccessListener { if (result.isActive) result.resume(it) }
            .addOnFailureListener { if (result.isActive) result.resumeWithException(it) }
    }
    suspend fun register(context: Context, api: Api, owner: String) {
        if (!configured(context)) return
        val token = token()
        if (Vault(context).load()?.token != api.credentials.token) return
        api.call("v1/devices", "POST", obj("platform" to "android", "token" to token, "environment" to "production", "bundle_id" to context.packageName, "label" to "Burrow Android"))
        if (Vault(context).load()?.token == api.credentials.token) context.getSharedPreferences("push", Context.MODE_PRIVATE).edit().putString("owner", owner).apply()
    }
    suspend fun unregister(context: Context, api: Api) {
        if (BuildConfig.PUSH_CONFIGURED) {
            try { api.call("v1/devices/${android.net.Uri.encode(token())}", "DELETE") }
            catch (e: ApiException) { if (e.status != 404) throw e }
        }
        clear(context)
    }
    fun clear(context: Context) {
        context.getSharedPreferences("push", Context.MODE_PRIVATE).edit().clear().apply()
        context.getSystemService(NotificationManager::class.java).cancelAll()
        route.value = null
    }
    fun receiveIntent(intent: Intent?) {
        val owner = intent?.getStringExtra("burrow_owner") ?: return
        route.value = PushRoute(owner, intent.getStringExtra("burrow_conversation").orEmpty())
    }
    fun show(context: Context, data: Map<String,String>) {
        if (!configured(context) || runCatching { Vault(context).load() }.getOrNull() == null) return
        val owner = data["owner_id"] ?: return
        if (context.getSharedPreferences("push", Context.MODE_PRIVATE).getString("owner", null) != owner) return
        val manager = context.getSystemService(NotificationManager::class.java)
        manager.createNotificationChannel(NotificationChannel(CHANNEL, "Questions and task updates", NotificationManager.IMPORTANCE_DEFAULT))
        val intent = Intent(context, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP)
            .putExtra("burrow_owner", owner).putExtra("burrow_conversation", data["conversation_id"])
        val id = data["inbox_id"].orEmpty().hashCode()
        val tap = PendingIntent.getActivity(context, id, intent, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        manager.notify(id, NotificationCompat.Builder(context, CHANNEL).setSmallIcon(android.R.drawable.ic_dialog_info)
            .setContentTitle("Burrow").setContentText("An update or action needs your attention.")
            .setContentIntent(tap).setAutoCancel(true).setVisibility(NotificationCompat.VISIBILITY_PRIVATE).build())
    }
}
class BurrowMessagingService: FirebaseMessagingService() {
    override fun onMessageReceived(message: RemoteMessage) { Push.show(this, message.data) }
    override fun onNewToken(token: String) {
        val credentials = runCatching { Vault(this).load() }.getOrNull() ?: return
        CoroutineScope(SupervisorJob() + Dispatchers.IO).launch {
            runCatching { val api = Api(credentials); val owner = api.call("v1/me").getJSONObject("user").getString("id"); Push.register(this@BurrowMessagingService, api, owner) }
        }
    }
}
