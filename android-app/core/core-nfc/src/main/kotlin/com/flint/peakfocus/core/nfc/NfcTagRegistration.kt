package com.flint.peakfocus.core.nfc

/** What a registration points at. Only app groups are supported in v1. */
enum class NfcTargetKind { APP_GROUP }

/** Break level a tag may start. HARDCORE is deliberately excluded: it requires confirmation. */
enum class NfcBreakLevel { EASY, HARDER }

/**
 * Schema-2 registration record.
 *
 * The token is the identity: it is written on the sticker and is the registry key. It is **not**
 * authentication — a copied sticker carries the same token, and impact is tiered instead.
 *
 * `targetId` is an existing saved app-group id. It is opaque here; resolution happens against the
 * live group list and refuses unless exactly one group matches.
 */
data class NfcTagRegistration(
    val tokenHex: String,
    val alias: String,
    val targetKind: NfcTargetKind,
    val targetId: String,
    val durationMinutes: Int,
    val breakLevel: NfcBreakLevel,
    val enabled: Boolean,
    val createdAtMs: Long,
    val uidHintHex: String? = null,
    val schemaVersion: Int = SCHEMA_VERSION,
) {
    companion object {
        const val SCHEMA_VERSION = 2
        const val MAX_ALIAS_SCALARS = 64
        const val MIN_DURATION_MINUTES = 1
        const val MAX_DURATION_MINUTES = 1440
    }
}

enum class NfcRegistrationError {
    TOKEN_INVALID,
    ALIAS_EMPTY,
    ALIAS_TOO_LONG,
    ALIAS_CONTROL_CHARS,
    TARGET_KIND_UNSUPPORTED,
    TARGET_EMPTY,
    DURATION_RANGE,
    BREAK_LEVEL_UNSUPPORTED,
    UID_HINT_INVALID,
    SCHEMA_UNSUPPORTED,
}

/** Canonical registry key: 32 lowercase hex characters, or null when the shape is wrong. */
fun canonicalTokenHex(raw: String?): String? {
    val v = raw?.trim()?.lowercase() ?: return null
    if (v.length != 32) return null
    if (!v.all { it in "0123456789abcdef" }) return null
    if (v.all { it == '0' }) return null
    return v
}

/** Unicode scalar values (D-19): matches the contract, not UTF-16 length. */
fun aliasScalarCount(alias: String): Int = alias.codePoints().count().toInt()

fun validateRegistration(r: NfcTagRegistration?): NfcRegistrationError? {
    if (r == null) return NfcRegistrationError.TOKEN_INVALID
    if (r.schemaVersion != NfcTagRegistration.SCHEMA_VERSION) return NfcRegistrationError.SCHEMA_UNSUPPORTED
    if (canonicalTokenHex(r.tokenHex) == null) return NfcRegistrationError.TOKEN_INVALID
    if (r.alias.trim().isEmpty()) return NfcRegistrationError.ALIAS_EMPTY
    if (aliasScalarCount(r.alias) > NfcTagRegistration.MAX_ALIAS_SCALARS) return NfcRegistrationError.ALIAS_TOO_LONG
    if (r.alias.any { it < ' ' || it == '\u007F' }) return NfcRegistrationError.ALIAS_CONTROL_CHARS
    if (r.targetKind != NfcTargetKind.APP_GROUP) return NfcRegistrationError.TARGET_KIND_UNSUPPORTED
    if (r.targetId.trim().isEmpty()) return NfcRegistrationError.TARGET_EMPTY
    if (r.durationMinutes !in NfcTagRegistration.MIN_DURATION_MINUTES..NfcTagRegistration.MAX_DURATION_MINUTES) {
        return NfcRegistrationError.DURATION_RANGE
    }
    if (r.breakLevel == NfcBreakLevel.EASY || r.breakLevel == NfcBreakLevel.HARDER) {
        // supported
    } else {
        return NfcRegistrationError.BREAK_LEVEL_UNSUPPORTED
    }
    val uid = r.uidHintHex
    if (uid != null) {
        if (uid.length % 2 != 0 || uid.length > 14 || !uid.all { it in "0123456789abcdef" }) {
            return NfcRegistrationError.UID_HINT_INVALID
        }
    }
    return null
}
