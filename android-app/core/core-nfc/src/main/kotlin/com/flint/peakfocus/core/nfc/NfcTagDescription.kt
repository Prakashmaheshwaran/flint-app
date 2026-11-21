package com.flint.peakfocus.core.nfc

import java.io.IOException

/**
 * Turns whatever a tag exposes into an honest reading — and nothing else.
 *
 * Deliberately pure: the Android binding supplies a reader that may throw, this decides the
 * outcome. That keeps the exception behaviour (F-3) unit-testable without a device, and makes it
 * impossible for an unreadable tag to be reported as a recognised Flint tag.
 *
 * No side effects, no resolution, no execution.
 */
object NfcTagDescription {

    const val UNREADABLE = "This tag couldn't be read."
    const val NO_NDEF = "This tag has no NDEF data."
    const val NO_MESSAGE = "This tag has no readable message."
    const val FOREIGN = "Not a Flint tag (different record type)."
    const val RECOGNISED = "Flint tag recognised. Nothing runs yet."

    /** One NDEF record, reduced to what the contract needs. */
    class RawRecord(val mimeType: String?, val payload: ByteArray?)

    /** Structured reading: the screen needs the payload; the text helper keeps the copy in one place. */
    sealed interface NfcTagReading {
        data class Recognised(val tokenHex: String, val payload: ByteArray) : NfcTagReading
        data object Unreadable : NfcTagReading
        data object NoNdef : NfcTagReading
        data object NoMessage : NfcTagReading
        data object Foreign : NfcTagReading
        data class NotFlint(val reason: String) : NfcTagReading
    }

    /**
     * @param read returns the tag's records, or `null` when the tag has no NDEF technology.
     *        May throw — the platform can fail while reading.
     *
     * Exceptions are caught at this boundary ([IOException] and [RuntimeException], which covers
     * the unchecked failures `Ndef`/`Tag` can raise). They never escape into the reader callback,
     * and they never produce a recognised reading.
     */
    fun read(read: () -> List<RawRecord>?): NfcTagReading {
        val records = try {
            read()
        } catch (e: IOException) {
            return NfcTagReading.Unreadable
        } catch (e: RuntimeException) {
            return NfcTagReading.Unreadable
        }

        if (records == null) return NfcTagReading.NoNdef
        if (records.isEmpty()) return NfcTagReading.NoMessage

        val record = records.firstOrNull { it.mimeType == NfcPayload.MIME_TYPE } ?: return NfcTagReading.Foreign
        val payload = record.payload ?: return NfcTagReading.NoMessage

        return when (val result = NfcPayload.decode(payload)) {
            is NfcPayloadResult.FlintTag -> NfcTagReading.Recognised(NfcPayload.hex(result.token), payload)
            is NfcPayloadResult.NotFlint ->
                NfcTagReading.NotFlint(result.reason.name.lowercase().replace('_', ' '))
        }
    }

    fun describe(read: () -> List<RawRecord>?): String = read(read).text()
}

/**
 * User-facing copy for a reading. Top-level so callers outside [NfcTagDescription] (the scan
 * screen) can render it without re-deriving the strings.
 */
fun NfcTagDescription.NfcTagReading.text(): String = when {
    this is NfcTagDescription.NfcTagReading.Recognised -> NfcTagDescription.RECOGNISED
    this is NfcTagDescription.NfcTagReading.Unreadable -> NfcTagDescription.UNREADABLE
    this is NfcTagDescription.NfcTagReading.NoNdef -> NfcTagDescription.NO_NDEF
    this is NfcTagDescription.NfcTagReading.NoMessage -> NfcTagDescription.NO_MESSAGE
    this is NfcTagDescription.NfcTagReading.Foreign -> NfcTagDescription.FOREIGN
    this is NfcTagDescription.NfcTagReading.NotFlint -> "Not a Flint tag: ${reason}."
    else -> NfcTagDescription.NO_MESSAGE
}
