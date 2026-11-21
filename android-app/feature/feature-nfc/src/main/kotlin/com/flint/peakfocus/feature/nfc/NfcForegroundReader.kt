package com.flint.peakfocus.feature.nfc

import android.app.Activity
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.nfc.NfcAdapter
import android.nfc.Tag
import android.nfc.tech.Ndef
import android.os.Build
import android.os.Handler
import android.os.Looper
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.ui.platform.LocalContext
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import com.flint.peakfocus.core.nfc.NfcAvailability
import com.flint.peakfocus.core.nfc.NfcCapability
import com.flint.peakfocus.core.nfc.NfcReaderArbiter
import com.flint.peakfocus.core.nfc.NfcReaderCommand
import com.flint.peakfocus.core.nfc.NfcReaderLifecycle
import com.flint.peakfocus.core.nfc.NfcTagDescription

/**
 * Process-wide reader-mode ownership.
 *
 * Reader mode is per-Activity, so the arbiter is reset whenever the host Activity changes: a
 * recreated Activity must not inherit "enabled" from the destroyed one, which would leave a reader
 * that emits no commands and therefore never turns on.
 *
 * Only an identity *token* is held, never the Activity itself - a static Activity reference would
 * outlive the instance it belongs to (lint: StaticFieldLeak).
 */
private object NfcReaderHost {
    val arbiter = NfcReaderArbiter()
    var activityId: Int = 0
}

/**
 * Foreground-only NFC reader for one owner.
 *
 * Two owners exist and are mutually exclusive:
 *  - `"app"` - the app-wide trigger, active while the tabs are visible, so a tap works during
 *    normal use (not only on the NFC screen);
 *  - `"nfc-screen"` - the management screen's explicit scan/program flow.
 *
 * The reader is enabled on resume, disabled on pause/destroy/dispose, re-evaluated when the
 * adapter is switched off/on, and a late tag callback after pause is dropped by
 * [NfcReaderLifecycle]. It never enables when NFC is absent or off, and it has no background or
 * locked-device behaviour: Android reader mode only exists while an Activity is resumed.
 */
@Composable
fun NfcForegroundReader(
    owner: String,
    active: Boolean,
    onTag: (Tag) -> Unit,
) {
    val context = LocalContext.current
    val lifecycleOwner = LocalLifecycleOwner.current
    val activity = context as? Activity
    val adapter = remember(context) { NfcAdapter.getDefaultAdapter(context) }
    val currentOnTag by rememberUpdatedState(onTag)

    DisposableEffect(active, owner, activity, adapter, lifecycleOwner) {
        if (!active || activity == null || adapter == null) {
            onDispose { }
        } else {
            if (NfcReaderHost.activityId != System.identityHashCode(activity)) {
                NfcReaderHost.activityId = System.identityHashCode(activity)
                NfcReaderHost.arbiter.reset()
            }
            val arbiter = NfcReaderHost.arbiter
            // Per-owner gate: a discovery delivered after pause must not be acted on.
            val gate = NfcReaderLifecycle()
            val mainHandler = Handler(Looper.getMainLooper())
            val callback = NfcAdapter.ReaderCallback { tag ->
                // Gate on the binder thread so the late-callback guard keeps its current semantics.
                if (gate.onTagReceived()) {
                    mainHandler.post {
                        // Re-check: a callback accepted on the binder thread can race disposal
                        // before posting, so a scan arriving during disposal is dropped.
                        if (gate.onTagReceived()) currentOnTag(tag)
                    }
                }
            }

            fun sync() {
                val availability = currentAvailability(context, adapter)
                gate.onResume(availability)
                apply(arbiter.enable(owner, availability), adapter, activity, callback)
            }

            fun stop() {
                gate.onPause()
                apply(arbiter.disable(owner), adapter, activity, callback)
            }

            val observer = LifecycleEventObserver { _, event ->
                when (event) {
                    Lifecycle.Event.ON_RESUME -> sync()
                    Lifecycle.Event.ON_PAUSE -> stop()
                    Lifecycle.Event.ON_DESTROY -> stop()
                    else -> Unit
                }
            }
            lifecycleOwner.lifecycle.addObserver(observer)

            val receiver = object : BroadcastReceiver() {
                override fun onReceive(c: Context?, i: Intent?) {
                    val availability = currentAvailability(context, adapter)
                    gate.onAvailabilityChanged(availability)
                    apply(arbiter.onAvailabilityChanged(availability), adapter, activity, callback)
                }
            }
            val filter = IntentFilter(NfcAdapter.ACTION_ADAPTER_STATE_CHANGED)
            val appContext = context.applicationContext
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                appContext.registerReceiver(receiver, filter, Context.RECEIVER_NOT_EXPORTED)
            } else {
                appContext.registerReceiver(receiver, filter)
            }

            if (lifecycleOwner.lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED)) sync()

            onDispose {
                lifecycleOwner.lifecycle.removeObserver(observer)
                runCatching { appContext.unregisterReceiver(receiver) }
                stop()
                // Drop any scan already posted but not yet delivered (including one that raced
                // past the binder-thread gate before disposal paused it).
                mainHandler.removeCallbacksAndMessages(null)
            }
        }
    }
}

/** Platform facts in, contract state out. */
internal fun currentAvailability(context: Context, adapter: NfcAdapter?): NfcAvailability =
    NfcCapability.classify(
        hasNfcFeature = context.packageManager.hasSystemFeature(android.content.pm.PackageManager.FEATURE_NFC),
        adapterPresent = adapter != null,
        adapterEnabled = adapter?.isEnabled == true,
    )

/** Applies the pure arbiter's decisions to the platform. */
private fun apply(
    commands: List<NfcReaderCommand>,
    adapter: NfcAdapter,
    activity: Activity,
    callback: NfcAdapter.ReaderCallback,
) {
    for (command in commands) {
        when (command) {
            is NfcReaderCommand.EnableReaderMode ->
                adapter.enableReaderMode(activity, callback, NfcAdapter.FLAG_READER_NFC_A, null)
            is NfcReaderCommand.DisableReaderMode ->
                adapter.disableReaderMode(activity)
        }
    }
}

/**
 * Android boundary: reduce the tag to raw records. Exceptions are caught inside
 * [NfcTagDescription.read], so an unreadable tag can never surface as a recognised Flint tag.
 */
fun readFlintTag(tag: Tag): NfcTagDescription.NfcTagReading = NfcTagDescription.read {
    val ndef = Ndef.get(tag) ?: return@read null
    val message = ndef.cachedNdefMessage ?: return@read emptyList()
    message.records.map { record -> NfcTagDescription.RawRecord(record.toMimeType(), record.payload) }
}
