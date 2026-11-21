package com.flint.peakfocus.debug

import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import com.flint.peakfocus.core.datastore.FlintPreferences
import com.flint.peakfocus.core.model.AppGroup
import com.flint.peakfocus.core.model.AppRef
import com.flint.peakfocus.core.model.DomainRef
import com.flint.peakfocus.core.nfc.NfcBreakLevel
import com.flint.peakfocus.core.nfc.NfcPayload
import com.flint.peakfocus.core.nfc.NfcTagRegistration
import com.flint.peakfocus.core.nfc.NfcTagRegistry
import com.flint.peakfocus.core.nfc.NfcTargetKind
import com.flint.peakfocus.core.nfc.NfcTriggerCoordinator
import com.flint.peakfocus.core.nfc.message
import com.flint.peakfocus.feature.blocklist.NfcSessionStarter
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch

/**
 * DEBUG-ONLY NFC pipeline driver (EV-1).
 *
 * This class lives in `app/src/debug`, so it is **not compiled into release builds** and cannot
 * appear in a release APK. It renders synthetic payloads into the **production** coordinator:
 * the same `NfcTagRegistry` (DataStore `nfc_tags_v1`), the same `NfcTriggerCoordinator`
 * (decode → debounce → lookup → enabled → target resolution → session port) and the same
 * `NfcSessionStarter` (`commitTimer`). Nothing is re-implemented here.
 *
 * It cannot touch real tags, cannot bypass parsing/registry/resolution/debounce/safety, and has no
 * NFC intent filter, so production scanning can never reach it.
 */
class NfcSimulatorActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setContent { SimulatorScreen() }
    }
}

private val TOKEN_REGISTERED = ByteArray(16) { (it + 1).toByte() }
private val TOKEN_DISABLED = ByteArray(16) { (it + 101).toByte() }
private val TOKEN_EMPTY_GROUP = ByteArray(16) { (it + 151).toByte() }
private val TOKEN_DOMAIN_ONLY = ByteArray(16) { (it + 201).toByte() }
private val TOKEN_UNKNOWN = ByteArray(16) { (it + 51).toByte() }

private fun registration(token: ByteArray, alias: String, targetId: String, enabled: Boolean = true) =
    NfcTagRegistration(
        tokenHex = NfcPayload.hex(token),
        alias = alias,
        targetKind = NfcTargetKind.APP_GROUP,
        targetId = targetId,
        durationMinutes = 30,
        breakLevel = NfcBreakLevel.EASY,
        enabled = enabled,
        createdAtMs = System.currentTimeMillis(),
    )

@Composable
private fun SimulatorScreen() {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val registry: NfcTagRegistry = remember { FlintPreferences.nfcTags(context) }
    val groups = remember { FlintPreferences.groups(context) }
    val coordinator = remember {
        NfcTriggerCoordinator(
            registry = registry,
            groups = { groups.groups.first() },
            session = NfcSessionStarter.create(context),
        )
    }
    var log by remember { mutableStateOf("Ready. Nothing is simulated unless you press a button.") }

    fun append(line: String) {
        log = line + "\n" + log
        if (log.length > 4000) log = log.take(4000)
    }

    suspend fun upsertGroup(id: String, name: String, apps: Set<AppRef>, domains: Set<DomainRef>) {
        groups.upsert(AppGroup(id = id, name = name, apps = apps, domains = domains))
    }

    fun trigger(label: String, payload: ByteArray?) {
        scope.launch {
            val outcome = coordinator.onTagPayload(payload)
            append("$label -> ${outcome.message()}")
        }
    }

    Column(
        modifier = Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        Text("NFC pipeline simulator (debug only)", style = MaterialTheme.typography.titleMedium)

        Button(onClick = {
            scope.launch {
                upsertGroup("sim-group", "Sim apps", setOf(AppRef("com.example.app")), emptySet())
                registry.clear()
                append("seed: " + (registry.add(registration(TOKEN_REGISTERED, "Sim registered", "sim-group")) ?: "ok"))
                append("seed disabled: " + (registry.add(registration(TOKEN_DISABLED, "Sim disabled", "sim-group", enabled = false)) ?: "ok"))
                upsertGroup("sim-empty", "Sim empty", emptySet(), emptySet())
                append("seed empty: " + (registry.add(registration(TOKEN_EMPTY_GROUP, "Sim empty group", "sim-empty")) ?: "ok"))
                upsertGroup("sim-domains", "Sim sites", emptySet(), setOf(DomainRef("example.com")))
                append("seed domain-only: " + (registry.add(registration(TOKEN_DOMAIN_ONLY, "Sim sites only", "sim-domains")) ?: "ok"))
                append("seed deleted target: " + (registry.add(registration(TOKEN_UNKNOWN.copyOf().also { it[0] = 9 }, "Sim deleted", "no-such-group")) ?: "ok"))
            }
        }) { Text("Seed fixtures") }

        Button(onClick = { trigger("valid registered", NfcPayload.encode(TOKEN_REGISTERED)) }) { Text("Trigger: valid registered") }
        Button(onClick = {
            // Two presses back-to-back exercise the 2 s per-token debounce.
            trigger("valid registered (repeat #1)", NfcPayload.encode(TOKEN_REGISTERED))
            trigger("valid registered (repeat #2)", NfcPayload.encode(TOKEN_REGISTERED))
        }) { Text("Trigger: repeat (debounce)") }
        Button(onClick = { trigger("unknown token", NfcPayload.encode(TOKEN_UNKNOWN)) }) { Text("Trigger: unknown token") }
        Button(onClick = { trigger("disabled", NfcPayload.encode(TOKEN_DISABLED)) }) { Text("Trigger: disabled") }
        Button(onClick = { trigger("empty group", NfcPayload.encode(TOKEN_EMPTY_GROUP)) }) { Text("Trigger: empty selection") }
        Button(onClick = { trigger("domain-only", NfcPayload.encode(TOKEN_DOMAIN_ONLY)) }) { Text("Trigger: domain-only") }
        Button(onClick = {
            val good = NfcPayload.encode(TOKEN_REGISTERED)!!.copyOf()
            good[5] = (good[5].toInt() xor 0x01).toByte()
            trigger("bad CRC", good)
        }) { Text("Trigger: bad CRC") }
        Button(onClick = {
            val v2 = NfcPayload.encode(TOKEN_REGISTERED)!!.copyOf()
            v2[0] = 0x02
            v2[18] = NfcPayload.crc8(v2, 0, 18).toByte()
            trigger("version 2", v2)
        }) { Text("Trigger: version 2") }
        Button(onClick = {
            val zero = ByteArray(19)
            zero[0] = 0x01
            zero[18] = NfcPayload.crc8(zero, 0, 18).toByte()
            trigger("zero token", zero)
        }) { Text("Trigger: zero token") }
        Button(onClick = { trigger("short payload", ByteArray(4)) }) { Text("Trigger: wrong length") }
        Button(onClick = { scope.launch { registry.clear(); append("registry cleared") } }) { Text("Clear registry") }

        Text(log, style = MaterialTheme.typography.bodySmall)
    }
}
