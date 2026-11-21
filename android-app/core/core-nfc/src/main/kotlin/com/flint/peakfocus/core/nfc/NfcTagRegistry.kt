package com.flint.peakfocus.core.nfc

enum class NfcRegistryError { DUPLICATE_TOKEN, INVALID_RECORD, NOT_FOUND }

/** Thrown when a stored registry cannot be read safely. Never partially applied. */
class NfcStoredRegistryCorrupt(message: String) : Exception(message)

/**
 * Local token → registration map.
 *
 * The interface is deliberately storage-agnostic so the orchestration stays unit-testable; the
 * DataStore implementation lives in `:core:core-datastore`.
 */
interface NfcTagRegistry {
    suspend fun get(tokenHex: String?): NfcTagRegistration?
    suspend fun add(registration: NfcTagRegistration): NfcRegistryError?
    suspend fun reassign(tokenHex: String, replacement: NfcTagRegistration): NfcRegistryError?
    suspend fun setEnabled(tokenHex: String, enabled: Boolean): NfcRegistryError?
    suspend fun remove(tokenHex: String): Boolean
    suspend fun all(): List<NfcTagRegistration>

    /** Explicit, user-confirmed reset. Clears this registry only. */
    suspend fun clear()
}

class InMemoryNfcTagRegistry(initial: List<NfcTagRegistration> = emptyList()) : NfcTagRegistry {

    private val byToken = LinkedHashMap<String, NfcTagRegistration>()

    init {
        initial.forEach { require(byToken.put(canonicalTokenHex(it.tokenHex)!!, it) == null) }
    }

    override suspend fun get(tokenHex: String?): NfcTagRegistration? {
        val key = canonicalTokenHex(tokenHex) ?: return null
        return byToken[key]
    }

    override suspend fun add(registration: NfcTagRegistration): NfcRegistryError? {
        if (validateRegistration(registration) != null) return NfcRegistryError.INVALID_RECORD
        val key = canonicalTokenHex(registration.tokenHex)!!
        if (byToken.containsKey(key)) return NfcRegistryError.DUPLICATE_TOKEN
        byToken[key] = registration
        return null
    }

    override suspend fun reassign(tokenHex: String, replacement: NfcTagRegistration): NfcRegistryError? {
        val key = canonicalTokenHex(tokenHex) ?: return NfcRegistryError.NOT_FOUND
        if (!byToken.containsKey(key)) return NfcRegistryError.NOT_FOUND
        if (validateRegistration(replacement) != null) return NfcRegistryError.INVALID_RECORD
        byToken[key] = replacement
        return null
    }

    override suspend fun setEnabled(tokenHex: String, enabled: Boolean): NfcRegistryError? {
        val key = canonicalTokenHex(tokenHex) ?: return NfcRegistryError.NOT_FOUND
        val existing = byToken[key] ?: return NfcRegistryError.NOT_FOUND
        byToken[key] = existing.copy(enabled = enabled)
        return null
    }

    override suspend fun remove(tokenHex: String): Boolean {
        val key = canonicalTokenHex(tokenHex) ?: return false
        return byToken.remove(key) != null
    }

    override suspend fun all(): List<NfcTagRegistration> = byToken.values.toList()

    override suspend fun clear() { byToken.clear() }
}

/**
 * Stored form. Decoding is all-or-nothing: a single bad record, an unknown schema version or a
 * duplicate token rejects the whole document so nothing is partially imported.
 */
object NfcRegistrationCodec {

    private const val HEADER = "FLINT-NFC-REGISTRY"
    private const val FORMAT_VERSION = "2"

    fun encode(records: List<NfcTagRegistration>): String {
        val sb = StringBuilder(HEADER).append('\t').append(FORMAT_VERSION).append('\n')
        records.sortedBy { it.tokenHex }.forEach { r ->
            sb.append(r.tokenHex).append('\t')
                .append(b64(r.alias)).append('\t')
                .append(r.targetKind.name).append('\t')
                .append(b64(r.targetId)).append('\t')
                .append(r.durationMinutes).append('\t')
                .append(r.breakLevel.name).append('\t')
                .append(if (r.enabled) '1' else '0').append('\t')
                .append(r.createdAtMs).append('\t')
                .append(r.uidHintHex ?: "").append('\t')
                .append(r.schemaVersion).append('\n')
        }
        return sb.toString()
    }

    @Throws(NfcStoredRegistryCorrupt::class)
    fun decode(text: String): List<NfcTagRegistration> {
        val lines = text.split('\n')
        val header = lines.firstOrNull()?.split('\t') ?: throw NfcStoredRegistryCorrupt("empty document")
        if (header.size != 2 || header[0] != HEADER) throw NfcStoredRegistryCorrupt("bad header")
        if (header[1] != FORMAT_VERSION) throw NfcStoredRegistryCorrupt("unsupported format ${header[1]}")

        val out = ArrayList<NfcTagRegistration>()
        val seen = HashSet<String>()
        for (line in lines.drop(1)) {
            if (line.isEmpty()) continue
            val f = line.split('\t')
            if (f.size != 10) throw NfcStoredRegistryCorrupt("bad record shape")

            val kind = runCatching { NfcTargetKind.valueOf(f[2]) }.getOrNull()
                ?: throw NfcStoredRegistryCorrupt("bad target kind")
            val level = runCatching { NfcBreakLevel.valueOf(f[5]) }.getOrNull()
                ?: throw NfcStoredRegistryCorrupt("bad break level")

            val record = NfcTagRegistration(
                tokenHex = f[0],
                alias = unb64(f[1]),
                targetKind = kind,
                targetId = unb64(f[3]),
                durationMinutes = f[4].toIntOrNull() ?: throw NfcStoredRegistryCorrupt("bad duration"),
                breakLevel = level,
                enabled = f[6] == "1",
                createdAtMs = f[7].toLongOrNull() ?: throw NfcStoredRegistryCorrupt("bad timestamp"),
                uidHintHex = f[8].ifEmpty { null },
                schemaVersion = f[9].toIntOrNull() ?: throw NfcStoredRegistryCorrupt("bad schema"),
            )

            if (validateRegistration(record) != null) throw NfcStoredRegistryCorrupt("invalid record")
            val key = canonicalTokenHex(record.tokenHex)!!
            if (!seen.add(key)) throw NfcStoredRegistryCorrupt("duplicate token")
            out.add(record)
        }
        return out
    }

    private fun b64(s: String): String =
        NfcBase64Url.encode(s.toByteArray(Charsets.UTF_8))

    private fun unb64(s: String): String = runCatching {
        String(NfcBase64Url.decode(s), Charsets.UTF_8)
    }.getOrElse { throw NfcStoredRegistryCorrupt("bad encoding") }
}
