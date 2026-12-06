package com.example.harness

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch
import org.json.JSONObject

@Composable fun ServerConfigurationScreen(model: BurrowModel, onBack: () -> Unit) {
    var data by remember { mutableStateOf<JSONObject?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    var reload by remember { mutableIntStateOf(0) }
    var editing by remember { mutableStateOf<JSONObject?>(null) }
    var value by remember { mutableStateOf("") }
    var apiKey by remember { mutableStateOf("") }
    var busy by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    LaunchedEffect(reload) {
        val client = model.api ?: return@LaunchedEffect
        try { val result = client.call("v1/admin/settings/server"); if (model.api === client) { data = result; error = null } }
        catch (e: CancellationException) { throw e }
        catch (e: Exception) { error = e.message }
    }
    Column {
        Heading("Server configuration", onBack)
        LazyColumn(contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            item {
                Text(if (data?.optBoolean("pending_restart") == true) "Saved changes are waiting. ${data?.text("apply")}" else "Changes apply after restarting Burrow. Running chats keep their current configuration.")
                error?.let { Text(it, color = MaterialTheme.colorScheme.error) }
                TextButton(onClick = { reload++ }) { Text("Refresh") }
                if (data == null && error == null) LinearProgressIndicator(Modifier.fillMaxWidth())
            }
            data?.rows("fields")?.groupBy { it.getJSONObject("definition").text("group") }?.forEach { (group, rows) ->
                item { Text(group, style = MaterialTheme.typography.titleSmall, modifier = Modifier.padding(top = 16.dp)) }
                if (group == "Deployment-managed") item { Text(data!!.text("deployment_note"), style = MaterialTheme.typography.bodySmall) }
                items(rows, key = { it.getJSONObject("definition").text("key") }) { row ->
                    val f = row.getJSONObject("definition")
                    val detail = if (f.text("kind") == "secret") (if (row.optBoolean("configured")) "Configured · hidden" else "Not configured") else row.text("value").ifBlank { "Automatic / not set" }
                    ListItem(headlineContent = { Text(f.text("label")) }, supportingContent = {
                        Text("$detail\n${if (row.optBoolean("pending")) "Saved · restart required" else "Source: ${row.text("source")}"}")
                    }, modifier = if (f.optBoolean("editable")) Modifier.clickable { editing = row; value = row.text("value"); apiKey = ""; error = null } else Modifier)
                }
            }
        }
    }
    editing?.let { row ->
        val f = row.getJSONObject("definition")
        fun save(reset: Boolean) {
            val client = model.api ?: return
            val revision = data?.text("revision") ?: return
            busy = true; error = null
            scope.launch {
                try {
                    val changes = JSONObject().put(f.text("key"), if (reset) JSONObject.NULL else value)
                    if (f.text("key") == "ENGINE_BASE_URL") changes.put("ENGINE_API_KEY", apiKey)
                    val result = client.call("v1/admin/settings/server", "PUT", obj("revision" to revision, "changes" to changes))
                    if (model.api === client) { data = result; editing = null }
                } catch (e: CancellationException) { throw e }
                catch (e: Exception) { error = e.message }
                finally { busy = false }
            }
        }
        AlertDialog(onDismissRequest = { if (!busy) editing = null }, title = { Text(f.text("label")) }, text = {
            Column(Modifier.verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                when (f.text("kind")) {
                    "boolean" -> Row { Checkbox(value == "1", { value = if (it) "1" else "0" }); Text("Enabled") }
                    "choice" -> {
                        val choices = f.getJSONArray("choices")
                        for (i in 0 until choices.length()) { val choice = choices.getString(i); Row { RadioButton(value == choice, { value = choice }); Text(choice) } }
                    }
                    else -> Field(f.text("label"), value, { value = it }, secret = f.text("kind") == "secret")
                }
                if (f.text("key") == "ENGINE_BASE_URL") {
                    Field("API key for this address", apiKey, { apiKey = it }, secret = true)
                    Text("Enter the key again. Empty means no key; the previous key will not be sent to the new address.", style = MaterialTheme.typography.bodySmall)
                }
                if (f.text("key") == "HARNESS_PUBLIC_URL") Text("Configure DNS, TLS and sign-in callbacks separately before applying this address.", style = MaterialTheme.typography.bodySmall)
                if (f.text("kind") == "secret") Text("Enter a replacement key, or leave empty and save to remove it.", style = MaterialTheme.typography.bodySmall)
                Text(data?.text("apply").orEmpty(), style = MaterialTheme.typography.bodySmall)
                error?.let { Text(it, color = MaterialTheme.colorScheme.error) }
                TextButton(enabled = !busy && row.optBoolean("override"), onClick = { save(true) }) { Text("Use deployment default") }
            }
        }, confirmButton = { TextButton(enabled = !busy, onClick = { save(false) }) { Text("Save for restart") } }, dismissButton = { TextButton(enabled = !busy, onClick = { editing = null }) { Text("Cancel") } })
    }
}
