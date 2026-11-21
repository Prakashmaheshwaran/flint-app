package com.flint.peakfocus.core.datastore

import androidx.datastore.core.DataStore
import androidx.datastore.preferences.core.Preferences
import androidx.datastore.preferences.core.edit
import kotlinx.coroutines.flow.first

/**
 * D-07 (Option C): a **cosmetic** side table mapping session rule id → app group id.
 *
 * Deliberately independent of `BlockRule` / `PrefsCodec`:
 *  - it never changes rule serialization, the arbiter, the protection policy or `commitTimer`;
 *  - it is written only **after** a session has been committed;
 *  - corrupt or missing data degrades to "alias only" and can never invalidate, remove or block a
 *    session.
 */
class NfcSessionContextStore(
    private val dataStore: DataStore<Preferences>,
) {

    /** Cosmetic write. Callers must already have committed the session. */
    suspend fun put(sessionId: String, groupId: String) {
        if (sessionId.isBlank() || groupId.isBlank()) return
        val current = readAll()
        write(current + (sessionId to groupId))
    }

    /** Group id for a session, or null when there is no (valid) mapping. */
    suspend fun get(sessionId: String): String? = readAll()[sessionId]

    /** Whole mapping for render-time lookups. Corrupt data yields an empty map. */
    suspend fun snapshot(): Map<String, String> = readAll()

    /**
     * Drop mappings for sessions that no longer exist. Active session ids are always kept, so
     * cleanup can never strip context from a live session. Touches only this key.
     */
    suspend fun removeExcept(activeSessionIds: Set<String>) {
        val current = readAll()
        val kept = current.filterKeys { it in activeSessionIds }
        if (kept.size != current.size) write(kept)
    }

    /** Whole-document read. Corrupt content yields an empty map — never an exception. */
    private suspend fun readAll(): Map<String, String> {
        val raw = dataStore.data.first()[PrefsKeys.NFC_SESSION_CONTEXT] ?: return emptyMap()
        return decode(raw)
    }

    private suspend fun write(map: Map<String, String>) {
        val encoded = map.entries.sortedBy { it.key }
            .joinToString("\n") { "${it.key}\t${it.value}" }
        dataStore.edit { prefs -> prefs[PrefsKeys.NFC_SESSION_CONTEXT] = encoded }
    }

    internal companion object {
        /** Tolerant: unknown/blank lines are ignored, never fatal. */
        fun decode(raw: String): Map<String, String> = raw.lineSequence()
            .filter { it.isNotBlank() }
            .mapNotNull { line ->
                val parts = line.split('\t')
                if (parts.size != 2) return@mapNotNull null
                val key = parts[0].trim()
                val value = parts[1].trim()
                if (key.isEmpty() || value.isEmpty()) null else key to value
            }
            .toMap()
    }
}
