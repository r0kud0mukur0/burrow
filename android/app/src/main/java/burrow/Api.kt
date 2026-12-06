package com.example.harness

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.launch
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import okhttp3.*
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.RequestBody.Companion.toRequestBody
import org.json.JSONArray
import org.json.JSONObject
import java.io.IOException
import java.util.concurrent.TimeUnit
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException

fun obj(vararg pairs: Pair<String, Any?>) = JSONObject().apply { pairs.forEach { (k, v) -> put(k, v ?: JSONObject.NULL) } }
fun JSONObject.text(key: String, fallback: String = "") = if (isNull(key)) fallback else optString(key, fallback)
fun JSONObject.rows(key: String = "data"): List<JSONObject> = optJSONArray(key)?.objects().orEmpty()
fun JSONArray.objects() = (0 until length()).mapNotNull { optJSONObject(it) }
fun List<JSONObject>.json() = JSONArray(this)

data class Credentials(val server: String, val token: String = "", val accessId: String = "", val accessSecret: String = "", val allowLocalHttp: Boolean = false)

object ServerAddress {
    fun normalize(input: String, allowLocalHttp: Boolean): String {
        val trimmed = input.trim().trimEnd('/')
        val url = (if ("://" in trimmed) trimmed else "https://$trimmed").toHttpUrlOrNull()
            ?: throw IllegalArgumentException("Enter a valid server address.")
        require(url.username.isEmpty() && url.password.isEmpty() && url.query == null && url.fragment == null) { "Use a server address without credentials, query or fragment." }
        val host = url.host
        val ipv4 = host.split('.').takeIf { it.size == 4 }?.mapNotNull { it.toIntOrNull()?.takeIf { n -> n in 0..255 } }.orEmpty()
        val local = host == "localhost" || host == "::1" || host.endsWith(".local") ||
            (ipv4.size == 4 && (ipv4[0] == 10 || ipv4[0] == 127 || (ipv4[0] == 192 && ipv4[1] == 168) || (ipv4[0] == 172 && ipv4[1] in 16..31)))
        require(url.isHttps || (allowLocalHttp && local)) { "Use HTTPS, or explicitly allow HTTP for a trusted local server." }
        return url.toString().trimEnd('/')
    }
}

class ApiException(val status: Int, message: String): IOException(message)
data class StreamEvent(val sequence: Int, val name: String, val data: JSONObject)

class SseParser {
    private var event = ""
    private var id = ""
    private val data = mutableListOf<String>()
    fun feed(line: String): StreamEvent? {
        if (line.isEmpty()) {
            val result = if (data.isEmpty()) null else StreamEvent(id.toIntOrNull() ?: 0, event.ifEmpty { "message" }, JSONObject(data.joinToString("\n")))
            data.clear(); event = ""
            return result
        }
        if (line.startsWith(':')) return null
        val field = line.substringBefore(':')
        val value = if (':' in line) line.substringAfter(':').removePrefix(" ") else ""
        when (field) { "data" -> data.add(value); "event" -> event = value; "id" -> if ('\u0000' !in value) id = value }
        return null
    }
}

class Api(val credentials: Credentials, private val http: OkHttpClient = OkHttpClient.Builder()
    .followRedirects(false).followSslRedirects(false).connectTimeout(20, TimeUnit.SECONDS)
    .readTimeout(90, TimeUnit.SECONDS).retryOnConnectionFailure(false).build()) {
    private val base = ServerAddress.normalize(credentials.server, credentials.allowLocalHttp).toHttpUrlOrNull()!!
    fun request(path: String, method: String = "GET", body: JSONObject? = null, headers: Map<String, String> = emptyMap()): Request {
        require(!path.startsWith('/') && !path.contains("://") && !path.split('/').contains(".."))
        val url = (base.toString().trimEnd('/') + "/" + path).toHttpUrlOrNull() ?: error("Invalid API path")
        val req = Request.Builder().url(url).header("Accept", "application/json")
        if (credentials.token.isNotEmpty()) req.header("Authorization", "Bearer ${credentials.token}")
        if (credentials.accessId.isNotEmpty()) req.header("CF-Access-Client-Id", credentials.accessId).header("CF-Access-Client-Secret", credentials.accessSecret)
        headers.forEach { (k,v) -> req.header(k,v) }
        return req.method(method, if (method in listOf("GET", "HEAD")) null else (body?.toString() ?: "").toRequestBody("application/json".toMediaType())).build()
    }
    @OptIn(kotlinx.coroutines.ExperimentalCoroutinesApi::class)
    private suspend fun execute(request: Request): Response = suspendCancellableCoroutine { continuation ->
        val call = http.newCall(request)
        continuation.invokeOnCancellation { call.cancel() }
        call.enqueue(object: Callback {
            override fun onFailure(call: Call, e: IOException) { if (continuation.isActive) continuation.resumeWithException(e) }
            override fun onResponse(call: Call, response: Response) { continuation.resume(response) { response.close() } }
        })
    }
    private fun check(response: Response) {
        if (response.isSuccessful) return
        val raw = response.body?.string().orEmpty()
        val error = runCatching { JSONObject(raw).optJSONObject("error") }.getOrNull()
        val message = error?.text("message").orEmpty().ifEmpty {
            when (response.code) {
                401 -> "Your session expired. Sign in again."
                403, in 300..399 -> "Access was refused. Check your account and Cloudflare Access settings."
                409 -> "This changed on another device. Refresh and try again."
                else -> "The server returned error ${response.code}. Try again."
            }
        }
        throw ApiException(response.code, message)
    }
    suspend fun call(path: String, method: String = "GET", body: JSONObject? = null, headers: Map<String,String> = emptyMap()): JSONObject = withContext(Dispatchers.IO) {
        execute(request(path, method, body, headers)).use { response ->
            check(response)
            val text = response.body?.string().orEmpty()
            if (text.isBlank()) JSONObject() else JSONObject(text)
        }
    }
    suspend fun stream(path: String, after: Int = 0, onEvent: suspend (StreamEvent) -> Unit) = withContext(Dispatchers.IO) { coroutineScope {
        val request = request(path, headers = mapOf("Accept" to "text/event-stream", "Last-Event-ID" to after.toString()))
        val call = http.newCall(request)
        val cancellation = launch(start = CoroutineStart.UNDISPATCHED) { try { awaitCancellation() } finally { call.cancel() } }
        try {
            call.execute().use { response ->
                check(response)
                val parser = SseParser()
                val source = response.body?.source() ?: throw IOException("The server returned an empty stream.")
                while (!source.exhausted()) {
                    val event = parser.feed(source.readUtf8Line() ?: break) ?: continue
                    onEvent(event)
                    if (path.startsWith("v1/runs/") && event.name == "run.ended") break
                }
            }
        } catch (e: IOException) { currentCoroutineContext().ensureActive(); throw e }
        finally { cancellation.cancel(); call.cancel() }
    } }
    suspend fun upload(name: String, mime: String, bytes: ByteArray): JSONObject = withContext(Dispatchers.IO) {
        require(bytes.size <= 25 * 1024 * 1024) { "Choose a file smaller than 25 MB." }
        val body = MultipartBody.Builder().setType(MultipartBody.FORM).addFormDataPart("file", name, bytes.toRequestBody(mime.toMediaType())).build()
        execute(request("v1/files", "POST").newBuilder().post(body).build()).use { response -> check(response); JSONObject(response.body!!.string()) }
    }
}
