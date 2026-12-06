package com.example.harness

import org.junit.Assert.*
import org.junit.Test

class AIConsentTest {
    @Test fun consentIsSpecificToAccountServerAndServices() {
        val baseline = AIConsent.scope("https://one.example", "a", listOf("OpenAI", "Local"))
        assertEquals(baseline, AIConsent.scope("https://one.example", "a", listOf("Local", "OpenAI", "Local")))
        assertNotEquals(baseline, AIConsent.scope("https://two.example", "a", listOf("OpenAI", "Local")))
        assertNotEquals(baseline, AIConsent.scope("https://one.example", "b", listOf("OpenAI", "Local")))
        assertNotEquals(baseline, AIConsent.scope("https://one.example", "a", listOf("OpenAI", "Local", "Anthropic")))
    }
}
