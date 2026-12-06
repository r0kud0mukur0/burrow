package com.example.harness

import kotlinx.coroutines.*
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import org.junit.Assert.*
import org.junit.Test
import java.util.concurrent.TimeUnit

class ApiTest {
    @Test fun credentialsCannotBeSentToUnapprovedCleartextHosts() {
        assertEquals("https://burrow.example", ServerAddress.normalize("burrow.example/", false))
        assertEquals("http://192.168.1.8:3100", ServerAddress.normalize("http://192.168.1.8:3100", true))
        for (address in listOf("http://example.com", "http://192.168.1.8", "https://user:password@host", "https://host?key=secret", "https://host#fragment", "file:///private")) {
            assertTrue(address, runCatching { ServerAddress.normalize(address, false) }.isFailure)
        }
        assertTrue(runCatching { ServerAddress.normalize("http://example.com", true) }.isFailure)
        assertTrue(runCatching { ServerAddress.normalize("http://10.0.0.1.example.com", true) }.isFailure)
    }
    @Test fun parserPreservesUnicodeMultilineAndEventSequence() {
        val parser = SseParser()
        assertNull(parser.feed(": heartbeat")); assertNull(parser.feed(""))
        parser.feed("id: 12"); parser.feed("event: message.delta")
        parser.feed("data: {\"text\":"); parser.feed("data: \"مرحبا 👋\"}")
        val event = parser.feed("")!!
        assertEquals(12, event.sequence); assertEquals("message.delta", event.name); assertEquals("مرحبا 👋", event.data.getString("text"))
        parser.feed("id: bad\u0000id"); parser.feed("data: {}")
        assertEquals(12, parser.feed("")!!.sequence)
    }
    @Test fun redirectNeverForwardsSessionOrAccessCredentials() = runBlocking {
        MockWebServer().use { server -> MockWebServer().use { destination ->
            server.enqueue(MockResponse().setResponseCode(302).setHeader("Location", destination.url("/")))
            val api = Api(Credentials(server.url("/").newBuilder().host("127.0.0.1").build().toString(), "test-token", "test-access", "test-secret", true))
            assertTrue(runCatching { api.call("v1/me") }.exceptionOrNull() is ApiException)
            assertEquals(0, destination.requestCount)
            val request = server.takeRequest()
            assertEquals("Bearer test-token", request.getHeader("Authorization"))
            assertEquals("test-secret", request.getHeader("CF-Access-Client-Secret"))
        } }
    }
    @Test fun resumeUsesSavedSequenceAndDoesNotPostAnotherMessage() = runBlocking {
        MockWebServer().use { server ->
            server.enqueue(MockResponse().setHeader("Content-Type", "text/event-stream").setBody("id: 9\nevent: message.delta\ndata: {\"text\":\"world\"}\n\nid: 10\nevent: run.ended\ndata: {\"status\":\"done\"}\n\n"))
            val events = mutableListOf<StreamEvent>()
            Api(Credentials(server.url("/").newBuilder().host("127.0.0.1").build().toString(), allowLocalHttp = true)).stream("v1/runs/run-1/events", 8) { events.add(it) }
            val request = server.takeRequest()
            assertEquals("GET", request.method); assertEquals("8", request.getHeader("Last-Event-ID"))
            assertEquals(listOf(9,10), events.map { it.sequence }); assertEquals(1, server.requestCount)
        }
    }
    @Test fun cancellingStreamClosesBlockedRead() = runBlocking {
        MockWebServer().use { server ->
            server.enqueue(MockResponse().setSocketPolicy(okhttp3.mockwebserver.SocketPolicy.NO_RESPONSE))
            val job = launch { Api(Credentials(server.url("/").newBuilder().host("127.0.0.1").build().toString(), allowLocalHttp = true)).stream("v1/events") {} }
            withContext(Dispatchers.IO) { assertNotNull(server.takeRequest(3, TimeUnit.SECONDS)) }
            withTimeout(2_000) { job.cancelAndJoin() }
        }
    }
    @Test fun acceptedSendRetainsIdempotencyKeyAndSelectedModel() = runBlocking {
        MockWebServer().use { server ->
            server.enqueue(MockResponse().setResponseCode(202).setBody("{\"run_id\":\"run-1\"}"))
            val api = Api(Credentials(server.url("/").newBuilder().host("127.0.0.1").build().toString(), allowLocalHttp = true))
            val result = api.call("v1/conversations/chat-1/messages", "POST", obj("content" to "Continue", "model" to "api:openrouter/gemini", "stream" to false), mapOf("Idempotency-Key" to "stable-key"))
            assertEquals("run-1", result.getString("run_id"))
            val request = server.takeRequest()
            assertEquals("stable-key", request.getHeader("Idempotency-Key"))
            assertTrue(request.body.readUtf8().contains("api:openrouter/gemini"))
        }
    }
}
