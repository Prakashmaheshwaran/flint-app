package com.flint.peakfocus.core.datastore

import androidx.datastore.core.DataStore
import androidx.datastore.preferences.core.Preferences
import androidx.datastore.preferences.core.emptyPreferences
import androidx.datastore.preferences.core.stringPreferencesKey
import com.flint.peakfocus.core.model.AccessClockStamp
import com.flint.peakfocus.core.model.AppRef
import com.flint.peakfocus.core.model.BlockRule
import com.flint.peakfocus.core.model.BlockTargets
import com.flint.peakfocus.core.model.BreakLevel
import com.flint.peakfocus.core.nfc.NfcBreakLevel
import com.flint.peakfocus.core.nfc.NfcRegistrationCodec
import com.flint.peakfocus.core.nfc.NfcStoredRegistryCorrupt
import com.flint.peakfocus.core.nfc.NfcTagRegistration
import com.flint.peakfocus.core.nfc.NfcTargetKind
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.Calendar
import java.util.TimeZone

/**
 * Phase C (recovery scoping) and Phase D (concurrency) against the **production** stores.
 * Uses a serial, in-memory DataStore fake — the same pattern as `EditorCommitmentStoreTest`.
 */
class NfcTagStoreTest {

    private class Disk(initial: Preferences = emptyPreferences()) : DataStore<Preferences> {
        val values = MutableStateFlow(initial)
        private val lock = Mutex()
        override val data: Flow<Preferences> = values
        override suspend fun updateData(transform: suspend (Preferences) -> Preferences): Preferences =
            lock.withLock {
                val next = transform(values.value)
                values.value = next
                next
            }
    }

    private val at = Calendar.getInstance(TimeZone.getTimeZone("UTC")).apply {
        clear(); set(2026, Calendar.OCTOBER, 28, 10, 0)
    }.timeInMillis
    private fun clock(wall: Long = 0) = AccessClockStamp(at + wall, 10_000 + wall, "boot")
    private val safe = EditorSafety(true)

    private val registration = NfcTagRegistration(
        tokenHex = "000102030405060708090a0b0c0d0e0f",
        alias = "Bedroom",
        targetKind = NfcTargetKind.APP_GROUP,
        targetId = "group-1",
        durationMinutes = 30,
        breakLevel = NfcBreakLevel.EASY,
        enabled = true,
        createdAtMs = 1_700_000_000_000L,
    )

    private fun sessionRule(start: Long): BlockRule = BlockRule(
        id = CONTRACT_TIMER_ID_PREFIX + "$start-nfc",
        name = "NFC",
        targets = BlockTargets(apps = setOf(AppRef("com.example.a"))),
        schedule = null,
        breakLevel = BreakLevel.EASY,
        expiresAtEpochMs = start + 30 * 60_000L,
    )

    // ---------------- Phase C ----------------

    @Test
    fun `reset removes only nfc_tags_v1 and leaves rules untouched`() = runBlocking {
        val rulesKey = stringPreferencesKey("block_rules_v1")
        val disk = Disk()
        disk.updateData { prefs ->
            prefs.toMutablePreferences().apply {
                this[rulesKey] = "RULES-SENTINEL"
                this[PrefsKeys.NFC_TAGS] = NfcRegistrationCodec.encode(listOf(registration))
            }
        }
        val store = DataStoreNfcTagStore(disk)

        assertEquals(1, store.all().size)
        store.clear()

        assertNull(disk.values.value[PrefsKeys.NFC_TAGS])
        assertEquals("rules must be untouched", "RULES-SENTINEL", disk.values.value[rulesKey])
    }

    @Test
    fun `corrupt data is preserved, never partially returned, and never overwritten`() = runBlocking {
        val rulesKey = stringPreferencesKey("block_rules_v1")
        val disk = Disk()
        disk.updateData { prefs ->
            prefs.toMutablePreferences().apply {
                this[rulesKey] = "RULES-SENTINEL"
                this[PrefsKeys.NFC_TAGS] = "NOT-A-REGISTRY"
            }
        }
        val store = DataStoreNfcTagStore(disk)

        try {
            store.all()
            throw AssertionError("expected NfcStoredRegistryCorrupt")
        } catch (expected: NfcStoredRegistryCorrupt) {
            // whole load rejected
        }
        assertEquals("corrupt bytes preserved", "NOT-A-REGISTRY", disk.values.value[PrefsKeys.NFC_TAGS])
        assertEquals("rules untouched by the failed read", "RULES-SENTINEL", disk.values.value[rulesKey])

        // A write attempt must fail *before* touching storage, so the corrupt bytes survive.
        try {
            store.add(registration)
            throw AssertionError("expected NfcStoredRegistryCorrupt")
        } catch (expected: NfcStoredRegistryCorrupt) {
            // refused
        }
        assertEquals("corrupt bytes preserved after refused write", "NOT-A-REGISTRY", disk.values.value[PrefsKeys.NFC_TAGS])

        // Explicit reset is the only thing that clears it.
        store.clear()
        assertNull(disk.values.value[PrefsKeys.NFC_TAGS])
        assertEquals("rules untouched by reset", "RULES-SENTINEL", disk.values.value[rulesKey])
    }

    // ---------------- Phase D ----------------

    @Test
    fun `two simultaneous starts create exactly one session`() = runBlocking {
        val disk = Disk()
        val store = DataStoreEditorCommitmentStore(disk) { "UTC" }
        store.reconcile(clock())

        val results = listOf(
            async(Dispatchers.Default) { store.commitTimer(sessionRule(at + 1), clock(), safe) },
            async(Dispatchers.Default) { store.commitTimer(sessionRule(at + 2), clock(), safe) },
        ).awaitAll()

        assertEquals("exactly one start wins", 1, results.count { it is TimerStartResult.Applying })
        assertEquals("the other is refused", 1, results.count { it is TimerStartResult.Rejected })

        val persisted = DataStoreBlockRulesStore(disk).rules.first()
            .count { it.id.startsWith(BlockRule.SESSION_ID_PREFIX) }
        assertEquals("no duplicate session persisted", 1, persisted)
    }

    @Test
    fun `a refused concurrent start does not replace the running session`() = runBlocking {
        val disk = Disk()
        val store = DataStoreEditorCommitmentStore(disk) { "UTC" }
        store.reconcile(clock())

        val first = store.commitTimer(sessionRule(at + 1), clock(), safe)
        assertTrue(first is TimerStartResult.Applying)

        val second = store.commitTimer(sessionRule(at + 2), clock(), safe)
        assertTrue("an active session is not replaced", second is TimerStartResult.Rejected)

        val sessions = DataStoreBlockRulesStore(disk).rules.first()
            .filter { it.id.startsWith(BlockRule.SESSION_ID_PREFIX) }
        assertEquals(1, sessions.size)
        assertEquals(CONTRACT_TIMER_ID_PREFIX + "${at + 1}-nfc", sessions.single().id)
    }
}
