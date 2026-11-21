package com.flint.peakfocus.core.datastore

import androidx.datastore.core.DataStore
import androidx.datastore.preferences.core.Preferences
import androidx.datastore.preferences.core.edit
import com.flint.peakfocus.core.nfc.NfcRegistrationCodec
import com.flint.peakfocus.core.nfc.NfcRegistryError
import com.flint.peakfocus.core.nfc.NfcStoredRegistryCorrupt
import com.flint.peakfocus.core.nfc.NfcTagRegistration
import com.flint.peakfocus.core.nfc.NfcTagRegistry
import com.flint.peakfocus.core.nfc.canonicalTokenHex
import com.flint.peakfocus.core.nfc.validateRegistration
import kotlinx.coroutines.flow.first

/**
 * Durable NFC registration store (`nfc_tags_v1`), separate from the blocking rules so removing
 * NFC data can never touch a rule.
 *
 * Corruption policy (D-17): a bad document throws [NfcStoredRegistryCorrupt] from every read and
 * **no write ever happens on top of it**. That means the original bytes are preserved, nothing is
 * partially imported, and the UI can offer explicit recovery instead of silently showing "no tags".
 */
class DataStoreNfcTagStore(
    private val dataStore: DataStore<Preferences>,
) : NfcTagRegistry {

    override suspend fun get(tokenHex: String?): NfcTagRegistration? {
        val key = canonicalTokenHex(tokenHex) ?: return null
        return readAll().firstOrNull { canonicalTokenHex(it.tokenHex) == key }
    }

    override suspend fun add(registration: NfcTagRegistration): NfcRegistryError? {
        if (validateRegistration(registration) != null) return NfcRegistryError.INVALID_RECORD
        val current = readAll()                       // throws on corrupt -> no write
        val key = canonicalTokenHex(registration.tokenHex)!!
        if (current.any { canonicalTokenHex(it.tokenHex) == key }) return NfcRegistryError.DUPLICATE_TOKEN
        write(current + registration)
        return null
    }

    override suspend fun reassign(tokenHex: String, replacement: NfcTagRegistration): NfcRegistryError? {
        val key = canonicalTokenHex(tokenHex) ?: return NfcRegistryError.NOT_FOUND
        val current = readAll()
        if (current.none { canonicalTokenHex(it.tokenHex) == key }) return NfcRegistryError.NOT_FOUND
        if (validateRegistration(replacement) != null) return NfcRegistryError.INVALID_RECORD
        write(current.map { if (canonicalTokenHex(it.tokenHex) == key) replacement else it })
        return null
    }

    override suspend fun setEnabled(tokenHex: String, enabled: Boolean): NfcRegistryError? {
        val key = canonicalTokenHex(tokenHex) ?: return NfcRegistryError.NOT_FOUND
        val current = readAll()
        if (current.none { canonicalTokenHex(it.tokenHex) == key }) return NfcRegistryError.NOT_FOUND
        write(current.map { if (canonicalTokenHex(it.tokenHex) == key) it.copy(enabled = enabled) else it })
        return null
    }

    override suspend fun remove(tokenHex: String): Boolean {
        val key = canonicalTokenHex(tokenHex) ?: return false
        val current = readAll()
        val remaining = current.filterNot { canonicalTokenHex(it.tokenHex) == key }
        if (remaining.size == current.size) return false
        write(remaining)
        return true
    }

    override suspend fun all(): List<NfcTagRegistration> = readAll()

    /** Phase C: user-confirmed reset. Removes ONLY `nfc_tags_v1`; rules and preferences are untouched. */
    override suspend fun clear() {
        dataStore.edit { prefs -> prefs.remove(PrefsKeys.NFC_TAGS) }
    }

    /** Whole-document read. Throws [NfcStoredRegistryCorrupt]; never returns a partial list. */
    private suspend fun readAll(): List<NfcTagRegistration> {
        val raw = dataStore.data.first()[PrefsKeys.NFC_TAGS] ?: return emptyList()
        return NfcRegistrationCodec.decode(raw)
    }

    private suspend fun write(records: List<NfcTagRegistration>) {
        val encoded = NfcRegistrationCodec.encode(records)
        dataStore.edit { prefs -> prefs[PrefsKeys.NFC_TAGS] = encoded }
    }

}
