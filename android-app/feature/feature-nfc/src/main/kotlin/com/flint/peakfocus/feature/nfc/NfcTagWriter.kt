package com.flint.peakfocus.feature.nfc

import android.nfc.Tag
import android.nfc.tech.Ndef
import android.nfc.tech.NdefFormatable
import java.io.IOException
import com.flint.peakfocus.core.nfc.NfcPayload
import com.flint.peakfocus.core.nfc.NfcPayloadResult
import com.flint.peakfocus.core.nfc.NfcProvisionRefusal
import com.flint.peakfocus.core.nfc.NfcProvisionPlan
import com.flint.peakfocus.core.nfc.NfcProvisioning
import com.flint.peakfocus.core.nfc.NfcTagDescription

/**
 * The only code in Flint that writes to a sticker.
 *
 * Individually tested? No - an NDEF write needs real hardware. What *is* unit-tested is the
 * decision ([NfcProvisioning.decide]); this type only executes it, so the destructive surface is as
 * small as it can be.
 *
 * Non-destructive guarantees:
 *  - a tag carrying any existing record is never overwritten;
 *  - a tag carrying a Flint payload is never rewritten, only reported as registrable;
 *  - a read-only tag is refused before any write is attempted;
 *  - **no irreversible lock**: this file contains no `makeReadOnly`, no `formatReadOnly`, and no
 *    password/key write. Locking a user's sticker is not an operation Flint has.
 */
internal object NfcTagWriter {

    sealed interface Result {
        /** Written and read back successfully. */
        data class Programmed(val tokenHex: String) : Result

        /** Written, but the read-back did not match: never reported as a clean success. */
        data class UnverifiedWrite(val tokenHex: String) : Result

        /** Already a Flint tag: register this token instead of rewriting it. */
        data class AlreadyFlint(val tokenHex: String) : Result

        data class Refused(val message: String) : Result
    }

    private const val LOST = "The sticker moved away before it finished. Hold it still and retry."
    private const val FAILED = "This sticker couldn't be written. Nothing on it was changed."

    /**
     * Decides and writes in one step so the inspection and the write cannot disagree: the tag is
     * read, validated and written on the same connection.
     */
    fun program(tag: Tag, token: ByteArray): Result {
        val payload = NfcPayload.encode(token)
            ?: return Result.Refused(NfcProvisioning.refusalText(NfcProvisionRefusal.TOO_SMALL))

        val ndef = Ndef.get(tag)
        if (ndef != null) return writeFormatted(ndef, payload, token)

        val formatable = NdefFormatable.get(tag)
            ?: return Result.Refused(NfcProvisioning.refusalText(NfcProvisionRefusal.NOT_NDEF))
        return formatBlank(formatable, payload, token)
    }

    private fun writeFormatted(ndef: Ndef, payload: ByteArray, token: ByteArray): Result {
        return try {
            ndef.connect()
            val existing = runCatching { ndef.ndefMessage }.getOrNull()
            val records = existing?.records.orEmpty().map {
                NfcTagDescription.RawRecord(it.toMimeType(), it.payload)
            }
            when (val plan = NfcProvisioning.decide(records, ndef.isWritable, ndef.maxSize, token)) {
                is NfcProvisionPlan.RegisterExisting -> Result.AlreadyFlint(plan.tokenHex)
                is NfcProvisionPlan.Refuse ->
                    Result.Refused(NfcProvisioning.refusalText(plan.reason))
                is NfcProvisionPlan.Program -> {
                    ndef.writeNdefMessage(message(plan.payload))
                    if (verify(ndef, plan.token)) {
                        Result.Programmed(NfcPayload.hex(plan.token))
                    } else {
                        Result.UnverifiedWrite(NfcPayload.hex(plan.token))
                    }
                }
            }
        } catch (lost: IOException) {
            Result.Refused(LOST)
        } catch (other: RuntimeException) {
            Result.Refused(FAILED)
        } finally {
            runCatching { ndef.close() }
        }
    }

    private fun formatBlank(formatable: NdefFormatable, payload: ByteArray, token: ByteArray): Result {
        return try {
            formatable.connect()
            formatable.format(message(payload))
            // A tag discovered as NdefFormatable does not advertise Ndef until it is rediscovered,
            // so a read-back on this same Tag object usually cannot happen. `format()` is atomic and
            // throws on failure, so its return is the success signal; when the Ndef technology does
            // happen to be present we still verify and report a mismatch honestly.
            val readable = runCatching { Ndef.get(formatable.tag) }.getOrNull()
            val verified = readable?.let { ndef ->
                try {
                    ndef.connect()
                    verify(ndef, token)
                } finally {
                    runCatching { ndef.close() }
                }
            }
            // Only a positive read-back is reported as programmed. When the tag was discovered as
            // NdefFormatable its tech list predates formatting, so a read-back is usually impossible
            // on this same Tag object — that is reported as "written but unconfirmed", never as a
            // clean success, because the user needs to know the difference.
            if (verified == true) {
                Result.Programmed(NfcPayload.hex(token))
            } else {
                Result.UnverifiedWrite(NfcPayload.hex(token))
            }
        } catch (lost: IOException) {
            Result.Refused(LOST)
        } catch (other: RuntimeException) {
            Result.Refused(FAILED)
        } finally {
            runCatching { formatable.close() }
        }
    }

    /** Read back through the same connection: a write that cannot be verified is not a success. */
    private fun verify(ndef: Ndef, token: ByteArray): Boolean {
        val message = runCatching { ndef.ndefMessage }.getOrNull() ?: return false
        val record = message.records.firstOrNull { it.toMimeType() == NfcPayload.MIME_TYPE } ?: return false
        val decoded = NfcPayload.decode(record.payload)
        return decoded is NfcPayloadResult.FlintTag && decoded.token.contentEquals(token)
    }

    private fun message(payload: ByteArray) =
        android.nfc.NdefMessage(
            android.nfc.NdefRecord.createMime(NfcPayload.MIME_TYPE, payload),
        )
}
