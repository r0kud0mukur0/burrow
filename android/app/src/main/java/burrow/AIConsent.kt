package com.example.harness

import org.json.JSONArray

object AIConsent {
    const val disclosure = "Your messages, files, memories and relevant project or chat context are sent to your chosen Burrow server. AI requests share this content with the selected model's service, which may be operated by another company. Delegated tasks, automations and automatic fallback can use other services configured by your server administrator. These services process data under their own policies. Ask your administrator about retention and provider settings before sharing sensitive information."
    fun scope(server: String, user: String, services: List<String>): String =
        JSONArray(listOf("2", server, user) + services.distinct().sorted()).toString()
}
