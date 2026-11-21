package com.flint.peakfocus.feature.nfc

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.nfc.NfcAdapter
import android.nfc.Tag
import android.os.Build
import android.provider.Settings
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import com.flint.peakfocus.core.common.ui.FlintScreenHeader
import com.flint.peakfocus.core.model.AppGroup
import com.flint.peakfocus.core.nfc.NfcAvailability
import com.flint.peakfocus.core.nfc.NfcBreakLevel
import com.flint.peakfocus.core.nfc.NfcPayload
import com.flint.peakfocus.core.nfc.NfcProvisioning
import com.flint.peakfocus.core.nfc.NfcRegistryError
import com.flint.peakfocus.core.nfc.NfcTagDescription
import com.flint.peakfocus.core.nfc.NfcTagRegistration
import com.flint.peakfocus.core.nfc.NfcTagRegistry
import com.flint.peakfocus.core.nfc.NfcTargetKind
import com.flint.peakfocus.core.nfc.NfcTargetRegistrationError
import com.flint.peakfocus.core.nfc.NfcTargetResolver
import com.flint.peakfocus.core.nfc.text
import com.flint.peakfocus.core.nfc.validateRegistration
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * NFC tag management + foreground scanning.
 *
 * Covers the complete user flow: scan a sticker, register it against an existing saved selection,
 * name it, list it, reassign it, enable/disable it, remove it, and (with explicit confirmation)
 * reset registrations only.
 *
 * It does not define routines: a registration points at an existing app group.
 */
@Composable
fun NfcTagsScreen(
    registry: NfcTagRegistry,
    groupsProvider: suspend () -> List<AppGroup>,
    onPayload: suspend (ByteArray) -> String,
    onBack: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val context = LocalContext.current
    val adapter = remember(context) { NfcAdapter.getDefaultAdapter(context) }
    // Observed, not remembered: NFC can be switched off/on from Settings while this screen is open,
    // so the screen must reflect the current adapter state without being re-entered.
    var availability by remember(adapter) { mutableStateOf(currentAvailability(context, adapter)) }
    val lifecycleOwner = LocalLifecycleOwner.current
    val scope = rememberCoroutineScope()

    var records by remember { mutableStateOf<List<NfcTagRegistration>>(emptyList()) }
    var groups by remember { mutableStateOf<List<AppGroup>>(emptyList()) }
    var loadFailed by remember { mutableStateOf(false) }
    var scanMode by remember { mutableStateOf<ScanMode?>(null) }
    var programToken by remember { mutableStateOf<ByteArray?>(null) }
    // The reader must stay enabled while the write is in flight: disabling reader mode during an
    // NDEF write can drop the tag connection.
    var writing by remember { mutableStateOf(false) }
    var message by remember { mutableStateOf<String?>(null) }
    var pendingExisting by remember { mutableStateOf<NfcTagRegistration?>(null) }
    var pendingToken by remember { mutableStateOf<String?>(null) }
    var confirmReset by remember { mutableStateOf(false) }

    suspend fun reload() {
        loadFailed = false
        records = try {
            registry.all()
        } catch (corrupt: Exception) {
            loadFailed = true
            emptyList()
        }
        groups = try {
            groupsProvider()
        } catch (unavailable: Exception) {
            emptyList()
        }
    }

    LaunchedEffect(Unit) { reload() }

    /**
     * Live availability plus a refresh on resume.
     *
     * Two device-observed bugs are fixed here:
     *  - enabling NFC from the "Open NFC settings" button left this screen saying "NFC is turned
     *    off" until it was re-entered (availability was computed once per composition);
     *  - the registry list could be stale when the screen became visible again.
     *
     * The adapter broadcast covers toggles delivered while visible; the resume refresh covers a
     * toggle made in Settings while this screen was covered (and any registry change made
     * elsewhere). Both only update state, never the reader ownership rules.
     */
    DisposableEffect(adapter, lifecycleOwner) {
        val appContext = context.applicationContext
        fun refreshAvailability() {
            availability = currentAvailability(context, adapter)
            // NFC can be switched off mid-scan. The reader has already been disabled by the
            // arbiter, so leaving the "hold your sticker" prompt on screen would strand the user
            // waiting for a read that cannot happen. Cancel the scan and say why.
            if (availability !is NfcAvailability.Available && scanMode != null) {
                // The availability banner above already says why; cancel quietly rather than
                // repeating the same sentence in the message slot.
                scanMode = null
                programToken = null
                message = null
            }
        }
        val receiver = object : BroadcastReceiver() {
            override fun onReceive(receiverContext: Context?, intent: Intent?) {
                refreshAvailability()
            }
        }
        val filter = IntentFilter(NfcAdapter.ACTION_ADAPTER_STATE_CHANGED)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            appContext.registerReceiver(receiver, filter, Context.RECEIVER_NOT_EXPORTED)
        } else {
            appContext.registerReceiver(receiver, filter)
        }
        val observer = LifecycleEventObserver { _, event ->
            if (event == Lifecycle.Event.ON_RESUME) {
                refreshAvailability()
                scope.launch { reload() }
            }
        }
        lifecycleOwner.lifecycle.addObserver(observer)
        onDispose {
            lifecycleOwner.lifecycle.removeObserver(observer)
            runCatching { appContext.unregisterReceiver(receiver) }
        }
    }

    /**
     * 16 CSPRNG bytes, minted before the user touches a sticker so nothing suspends while the tag
     * is on the reader. Retried only for the (2^-128) case of an id that is already registered.
     */
    suspend fun uniqueToken(): ByteArray? {
        repeat(8) {
            val candidate = NfcProvisioning.freshToken()
            val taken = try {
                registry.get(NfcPayload.hex(candidate)) != null
            } catch (corrupt: Exception) {
                return null
            }
            if (!taken) return candidate
        }
        return null
    }

    fun onReading(reading: NfcTagDescription.NfcTagReading) {
        scanMode = null
        when (reading) {
            is NfcTagDescription.NfcTagReading.Recognised -> scope.launch {
                val existing = try {
                    registry.get(reading.tokenHex)
                } catch (corrupt: Exception) {
                    null
                }
                if (existing != null) {
                    // Already registered: execute it through the coordinator.
                    message = onPayload(reading.payload)
                } else {
                    pendingExisting = null
                    pendingToken = reading.tokenHex
                    message = null
                }
            }
            else -> message = reading.text()
        }
    }

    /**
     * Programming writes the approved 19-byte record to a blank sticker and then re-reads it. The
     * token was minted before the tap, so the write happens immediately on the live connection.
     * Nothing is ever locked, and a sticker that already carries data is refused by the decision
     * function rather than overwritten.
     */
    fun onTag(tag: Tag) {
        val mode = scanMode ?: return
        scanMode = null
        if (mode == ScanMode.Register) {
            onReading(readFlintTag(tag))
            return
        }
        val token = programToken ?: return
        programToken = null
        writing = true
        message = "Writing sticker..."
        scope.launch {
            val result = withContext(Dispatchers.IO) { NfcTagWriter.program(tag, token) }
            message = when (result) {
                is NfcTagWriter.Result.Programmed -> "Sticker written. Name it below."
                is NfcTagWriter.Result.UnverifiedWrite ->
                    "Sticker written, but it couldn't be confirmed. Scan it once before relying on it."
                is NfcTagWriter.Result.AlreadyFlint -> "This sticker already has a Flint tag. Name it below."
                is NfcTagWriter.Result.Refused -> result.message
            }
            val tokenHex = when (result) {
                is NfcTagWriter.Result.Programmed -> result.tokenHex
                is NfcTagWriter.Result.UnverifiedWrite -> result.tokenHex
                is NfcTagWriter.Result.AlreadyFlint -> result.tokenHex
                is NfcTagWriter.Result.Refused -> null
            }
            if (tokenHex != null) {
                pendingExisting = null
                pendingToken = tokenHex
            }
            writing = false
            reload()
        }
    }

    // Owner "nfc-screen": the app-wide trigger ("app") is inactive while this screen owns the reader.
    NfcForegroundReader(
        owner = "nfc-screen",
        active = scanMode != null || writing,
        onTag = { onTag(it) },
    )

    Column(
        modifier = modifier.fillMaxSize().verticalScroll(rememberScrollState())
            .padding(horizontal = 20.dp, vertical = 16.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        FlintScreenHeader("NFC tags", eyebrow = "Stickers & selections")

        when (availability) {
            is NfcAvailability.Unsupported -> Text(
                "This device doesn't have NFC hardware.",
                style = MaterialTheme.typography.bodyLarge,
            )
            is NfcAvailability.Disabled -> {
                Text("NFC is turned off.", style = MaterialTheme.typography.bodyLarge)
                OutlinedButton(onClick = { context.startActivity(Intent(Settings.ACTION_NFC_SETTINGS)) }) {
                    Text("Open NFC settings")
                }
            }
            is NfcAvailability.Available -> Unit
        }

        message?.let { Text(it, style = MaterialTheme.typography.bodyMedium) }

        if (loadFailed) {
            Text("NFC tags couldn't be loaded. Nothing was deleted.", style = MaterialTheme.typography.bodyMedium)
            OutlinedButton(onClick = { confirmReset = true }) { Text("Reset NFC tags") }
        }

        if (pendingToken != null) {
            RegistrationForm(
                tokenHex = pendingToken!!,
                existing = pendingExisting,
                groups = groups,
                onCancel = { pendingToken = null },
                onSave = { registration ->
                    scope.launch {
                        val result = if (pendingExisting == null) registry.add(registration)
                        else registry.reassign(registration.tokenHex, registration)
                        message = when (result) {
                            null -> if (pendingExisting == null) "Tag registered." else "Tag updated."
                            NfcRegistryError.DUPLICATE_TOKEN -> "That sticker is already registered."
                            NfcRegistryError.INVALID_RECORD -> "That registration isn't valid."
                            NfcRegistryError.NOT_FOUND -> "That tag no longer exists."
                        }
                        if (result == null) { pendingToken = null; pendingExisting = null }
                        reload()
                    }
                },
            )
        } else if (scanMode != null) {
            Text(
                if (scanMode == ScanMode.Program) {
                    "Hold the top of your phone against a blank sticker."
                } else {
                    "Hold the top of your phone against your Flint sticker."
                },
                style = MaterialTheme.typography.bodyLarge,
            )
            TextButton(onClick = { scanMode = null; programToken = null }) { Text("Cancel") }
        } else {
            Button(
                onClick = { message = null; scanMode = ScanMode.Register },
                enabled = availability is NfcAvailability.Available,
            ) { Text("Scan a tag") }

            // Writes the approved payload to a blank NTAG215 and registers it. Never locks it.
            OutlinedButton(
                onClick = {
                    message = null
                    scope.launch {
                        val token = uniqueToken()
                        if (token == null) {
                            message = "Couldn't create a new tag id. Nothing was written."
                        } else {
                            programToken = token
                            scanMode = ScanMode.Program
                        }
                    }
                },
                enabled = availability is NfcAvailability.Available,
            ) { Text("Program a new sticker") }
        }

        if (records.isEmpty() && !loadFailed && pendingToken == null) {
            Text("No tags registered yet.", style = MaterialTheme.typography.bodyMedium)
        }

        records.forEach { record ->
            RegistrationRow(
                record = record,
                groupName = groups.firstOrNull { it.id == record.targetId }?.name ?: "Missing selection",
                groups = groups,
                onToggle = { enabled ->
                    scope.launch { registry.setEnabled(record.tokenHex, enabled); reload() }
                },
                onReassign = { groupId ->
                    scope.launch {
                        val blocked = NfcTargetResolver.checkRegistrationTarget(groups, groupId)
                        message = if (blocked != null) {
                            when (blocked) {
                                NfcTargetRegistrationError.TARGET_MISSING -> "That selection no longer exists."
                                NfcTargetRegistrationError.TARGET_AMBIGUOUS ->
                                    "Two selections share that identifier. Delete the duplicate first."
                            }
                        } else {
                            when (registry.reassign(record.tokenHex, record.copy(targetId = groupId))) {
                                null -> "Selection changed."
                                NfcRegistryError.NOT_FOUND -> "That tag no longer exists."
                                NfcRegistryError.INVALID_RECORD -> "That registration isn't valid."
                                NfcRegistryError.DUPLICATE_TOKEN -> "That sticker is already registered."
                            }
                        }
                        reload()
                    }
                },
                onEditAlias = {
                    // Reuses the existing form: token, group id, target config and enabled state
                    // are prefilled, so only the alias can change. Cancelling writes nothing.
                    pendingExisting = record
                    pendingToken = record.tokenHex
                    message = null
                },
                onRemove = {
                    scope.launch { registry.remove(record.tokenHex); reload() }
                },
            )
        }

        if (records.isNotEmpty() || loadFailed) {
            TextButton(onClick = { confirmReset = true }) { Text("Reset NFC tags") }
        }

        Button(onClick = onBack) { Text("Done") }
    }

    if (confirmReset) {
        AlertDialog(
            onDismissRequest = { confirmReset = false },
            title = { Text("Reset NFC tags?") },
            text = {
                Text(
                    "This removes every NFC tag registration on this device. " +
                        "Your rules, selections and focus history are not affected.",
                )
            },
            confirmButton = {
                TextButton(onClick = {
                    confirmReset = false
                    scope.launch {
                        registry.clear()
                        message = "NFC tags reset."
                        reload()
                    }
                }) { Text("Reset") }
            },
            dismissButton = {
                TextButton(onClick = { confirmReset = false }) { Text("Cancel") }
            },
        )
    }
}

@Composable
private fun RegistrationForm(
    tokenHex: String,
    existing: NfcTagRegistration?,
    groups: List<AppGroup>,
    onCancel: () -> Unit,
    onSave: (NfcTagRegistration) -> Unit,
) {
    var alias by remember { mutableStateOf(existing?.alias ?: "") }
    // No default selection: the user must choose explicitly, so a tag can never be silently bound
    // to whichever selection happened to be first.
    var targetId by remember { mutableStateOf(existing?.targetId ?: "") }
    var minutes by remember { mutableStateOf(existing?.durationMinutes ?: 30) }
    var level by remember { mutableStateOf(existing?.breakLevel ?: NfcBreakLevel.EASY) }
    var error by remember { mutableStateOf<String?>(null) }

    val draft = NfcTagRegistration(
        tokenHex = tokenHex,
        alias = alias.trim(),
        targetKind = NfcTargetKind.APP_GROUP,
        targetId = targetId,
        durationMinutes = minutes,
        breakLevel = level,
        enabled = existing?.enabled ?: true,
        createdAtMs = existing?.createdAtMs ?: System.currentTimeMillis(),
    )

    Text(if (existing == null) "New tag" else "Edit tag", style = MaterialTheme.typography.titleMedium)
    Text("Sticker ${tokenHex.take(8)}…", style = MaterialTheme.typography.bodySmall)

    OutlinedTextField(
        value = alias,
        onValueChange = { alias = it; error = null },
        label = { Text("Name") },
        singleLine = true,
        modifier = Modifier.fillMaxWidth(),
    )

    PickerButton(
        label = "Selection",
        value = groups.firstOrNull { it.id == targetId }?.name ?: "Choose a selection",
        options = groups.map { it.id to it.name },
        onSelect = { targetId = it },
    )
    PickerButton(
        label = "Duration",
        value = "$minutes min",
        options = listOf(15, 25, 30, 45, 60, 90).map { it.toString() to "$it min" },
        onSelect = { minutes = it.toInt() },
    )
    PickerButton(
        label = "Break level",
        value = if (level == NfcBreakLevel.EASY) "Easy" else "Harder",
        options = listOf("EASY" to "Easy", "HARDER" to "Harder"),
        onSelect = { level = if (it == "EASY") NfcBreakLevel.EASY else NfcBreakLevel.HARDER },
    )

    error?.let { Text(it, style = MaterialTheme.typography.bodySmall) }

    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        Button(onClick = {
            val recordProblem = validateRegistration(draft)
            val targetProblem = NfcTargetResolver.checkRegistrationTarget(groups, targetId)
            when {
                recordProblem != null ->
                    error = "Check the name and selection (${recordProblem.name.lowercase()})."
                targetProblem == NfcTargetRegistrationError.TARGET_MISSING ->
                    error = "Choose a saved selection."
                targetProblem == NfcTargetRegistrationError.TARGET_AMBIGUOUS ->
                    error = "Two selections share that identifier. Delete the duplicate first."
                else -> onSave(draft)
            }
        }) { Text("Save") }
        TextButton(onClick = onCancel) { Text("Cancel") }
    }
}

@Composable
private fun RegistrationRow(
    record: NfcTagRegistration,
    groupName: String,
    groups: List<AppGroup>,
    onToggle: (Boolean) -> Unit,
    onReassign: (String) -> Unit,
    onEditAlias: () -> Unit,
    onRemove: () -> Unit,
) {
    Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Column(Modifier.weight(1f)) {
                Text(record.alias, style = MaterialTheme.typography.bodyLarge)
                Text(groupName, style = MaterialTheme.typography.bodySmall)
            }
            Switch(checked = record.enabled, onCheckedChange = onToggle)
        }
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            PickerButton(
                label = "Reassign",
                value = "Change selection",
                options = groups.map { it.id to it.name },
                onSelect = onReassign,
            )
            TextButton(onClick = onEditAlias) { Text("Edit alias") }
            TextButton(onClick = onRemove) { Text("Remove") }
        }
    }
}

@Composable
private fun PickerButton(
    label: String,
    value: String,
    options: List<Pair<String, String>>,
    onSelect: (String) -> Unit,
) {
    var open by remember { mutableStateOf(false) }
    Box {
        OutlinedButton(onClick = { open = true }, enabled = options.isNotEmpty()) { Text(value) }
        DropdownMenu(expanded = open, onDismissRequest = { open = false }) {
            options.forEach { (key, text) ->
                DropdownMenuItem(text = { Text(text) }, onClick = { onSelect(key); open = false })
            }
        }
    }
}

private enum class ScanMode { Register, Program }
