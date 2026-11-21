package com.flint.peakfocus.core.nfc

import java.security.SecureRandom

/**
 * Why a sticker cannot be programmed.
 *
 * Every value maps to exactly one user-facing sentence, so the UI can never invent a vague
 * "something went wrong" for a condition the contract already understands.
 */
enum class NfcProvisionRefusal {
    /** The tag exposes neither NDEF nor NDEF-formatable technology. */
    NOT_NDEF,

    /** The tag is write-protected or permanently locked. Never unlockable by Flint. */
    READ_ONLY,

    /** The tag already carries NDEF data that is not a Flint record. */
    OCCUPIED,

    /** The tag carries a record with the Flint MIME type that does not decode. */
    CORRUPT_FLINT,

    /** NDEF capacity cannot hold the fixed 19-byte record. */
    TOO_SMALL,
}

/**
 * What should happen to a sticker the user presented while programming.
 *
 * Programming is only ever offered for a sticker that carries **no** data. Flint never rewrites a
 * foreign record and never rewrites an existing Flint record: a tag that already has a Flint
 * payload is registered instead, which is non-destructive by construction.
 */
sealed interface NfcProvisionPlan {

    /** Blank sticker: write [payload] (the encoding of [token]) and then register [token]. */
    data class Program(val token: ByteArray, val payload: ByteArray) : NfcProvisionPlan {
        // ByteArray identity is not meaningful for equality; compare the payload bytes instead.
        override fun equals(other: Any?): Boolean =
            this === other ||
                (other is Program && token.contentEquals(other.token) && payload.contentEquals(other.payload))

        override fun hashCode(): Int = 31 * token.contentHashCode() + payload.contentHashCode()
    }

    /** The sticker already carries a valid Flint payload; register this token, do not rewrite. */
    data class RegisterExisting(val tokenHex: String) : NfcProvisionPlan

    data class Refuse(val reason: NfcProvisionRefusal) : NfcProvisionPlan
}

/**
 * Pure decision for programming a sticker, plus CSPRNG token generation.
 *
 * Kept out of the Android layer for the same reason [NfcTagDescription] is: the destructive part
 * (the actual NDEF write) must be the *only* thing the platform adds, so every refusal above is
 * unit-testable without a tag.
 *
 * Non-destructive guarantees, enforced here rather than by convention:
 *  - a tag with any existing record is never overwritten;
 *  - a tag that is not writable is never written;
 *  - this type has no `makeReadOnly` / lock operation at all.
 */
object NfcProvisioning {

    /** NDEF record overhead: TNF/flags, type length and payload length are one byte each here. */
    fun requiredBytes(): Int =
        3 + NfcPayload.MIME_TYPE.toByteArray(Charsets.US_ASCII).size + NfcPayload.LENGTH

    /** 16 CSPRNG bytes, never all-zero. [NfcPayload.encode] refuses an all-zero token. */
    fun freshToken(random: SecureRandom = SecureRandom()): ByteArray {
        val token = ByteArray(NfcPayload.TOKEN_BYTES)
        do {
            random.nextBytes(token)
        } while (token.all { it == 0.toByte() })
        return token
    }

    /**
     * @param records        the tag's current records, or `null` when the tag has no NDEF and no
     *                       NDEF-formatable technology. An NDEF-formatable but empty tag passes an
     *                       empty list.
     * @param writable       `Ndef.isWritable`, or `true` for a formatable-but-unformatted tag.
     * @param maxNdefBytes   `Ndef.maxSize`, or `null` when the capacity cannot be read before
     *                       formatting (the write itself then fails closed).
     * @param token          the candidate token, already checked for uniqueness by the caller.
     */
    fun decide(
        records: List<NfcTagDescription.RawRecord>?,
        writable: Boolean,
        maxNdefBytes: Int?,
        token: ByteArray,
    ): NfcProvisionPlan {
        if (records == null) return NfcProvisionPlan.Refuse(NfcProvisionRefusal.NOT_NDEF)

        val flintRecords = records.filter { it.mimeType == NfcPayload.MIME_TYPE }
        if (flintRecords.isNotEmpty()) {
            return when (val decoded = NfcPayload.decode(flintRecords.first().payload)) {
                is NfcPayloadResult.FlintTag ->
                    NfcProvisionPlan.RegisterExisting(NfcPayload.hex(decoded.token))
                is NfcPayloadResult.NotFlint ->
                    NfcProvisionPlan.Refuse(NfcProvisionRefusal.CORRUPT_FLINT)
            }
        }

        if (records.isNotEmpty()) return NfcProvisionPlan.Refuse(NfcProvisionRefusal.OCCUPIED)
        if (!writable) return NfcProvisionPlan.Refuse(NfcProvisionRefusal.READ_ONLY)

        val payload = NfcPayload.encode(token)
            ?: return NfcProvisionPlan.Refuse(NfcProvisionRefusal.TOO_SMALL)
        if (maxNdefBytes != null && maxNdefBytes < requiredBytes()) {
            return NfcProvisionPlan.Refuse(NfcProvisionRefusal.TOO_SMALL)
        }
        return NfcProvisionPlan.Program(token, payload)
    }

    /** One sentence per refusal. Used by the management screen and the programming flow. */
    fun refusalText(reason: NfcProvisionRefusal): String = when (reason) {
        NfcProvisionRefusal.NOT_NDEF -> "This sticker can't store Flint data."
        NfcProvisionRefusal.READ_ONLY -> "This sticker is locked and can't be written."
        NfcProvisionRefusal.OCCUPIED -> "This sticker already holds other data. Use a blank one."
        NfcProvisionRefusal.CORRUPT_FLINT -> "This sticker has a damaged Flint record. Use a blank one."
        NfcProvisionRefusal.TOO_SMALL -> "This sticker is too small for a Flint tag."
    }
}
