package com.flint.peakfocus.core.datastore

import androidx.datastore.core.DataStore
import androidx.datastore.preferences.core.Preferences
import androidx.datastore.preferences.core.emptyPreferences
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** D-07 Option C: the cosmetic session→group side table. Persistence only; no rules involved. */
class NfcSessionContextStoreTest {

    private class Disk(initial: Preferences = emptyPreferences()) : DataStore<Preferences> {
        val values = MutableStateFlow(initial)
        private val lock = Mutex()
        override val data: Flow<Preferences> = values
        override suspend fun updateData(transform: suspend (Preferences) -> Preferences): Preferences =
            lock.withLock { transform(values.value).also { values.value = it } }
    }

    @Test
    fun `put then get round trips the mapping`() = runBlocking {
        val store = NfcSessionContextStore(Disk())
        store.put("session-1", "group-a")
        assertEquals("group-a", store.get("session-1"))
    }

    @Test
    fun `an unknown session has no context`() = runBlocking {
        assertNull(NfcSessionContextStore(Disk()).get("missing"))
    }

    @Test
    fun `corrupt context never throws and degrades to alias only`() = runBlocking {
        val disk = Disk()
        disk.updateData { prefs ->
            prefs.toMutablePreferences().apply { this[PrefsKeys.NFC_SESSION_CONTEXT] = "garbage-without-tabs\n\u0000\n" }
        }
        val store = NfcSessionContextStore(disk)

        assertNull("corrupt data must not resolve a group", store.get("session-1"))

        // Still usable afterwards: a later write repairs the document.
        store.put("session-2", "group-b")
        assertEquals("group-b", store.get("session-2"))
    }

    @Test
    fun `malformed lines are ignored while valid ones survive`() = runBlocking {
        val disk = Disk()
        disk.updateData { prefs ->
            prefs.toMutablePreferences().apply {
                this[PrefsKeys.NFC_SESSION_CONTEXT] = "session-1\tgroup-a\nbroken\nsession-2\tgroup-b"
            }
        }
        val store = NfcSessionContextStore(disk)
        assertEquals("group-a", store.get("session-1"))
        assertEquals("group-b", store.get("session-2"))
    }

    @Test
    fun `cleanup keeps context for active sessions and drops the rest`() = runBlocking {
        val store = NfcSessionContextStore(Disk())
        store.put("active", "group-a")
        store.put("finished", "group-b")

        store.removeExcept(setOf("active"))

        assertEquals("group-a", store.get("active"))
        assertNull("ended session context is dropped", store.get("finished"))
    }

    @Test
    fun `cleanup with every session active removes nothing`() = runBlocking {
        val store = NfcSessionContextStore(Disk())
        store.put("a", "group-a")
        store.put("b", "group-b")

        store.removeExcept(setOf("a", "b"))

        assertEquals("group-a", store.get("a"))
        assertEquals("group-b", store.get("b"))
    }
}
