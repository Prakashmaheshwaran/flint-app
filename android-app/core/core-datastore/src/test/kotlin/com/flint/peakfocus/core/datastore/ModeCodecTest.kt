package com.flint.peakfocus.core.datastore

import com.flint.peakfocus.core.mode.Mode
import com.flint.peakfocus.core.mode.ModeBreakLevel
import com.flint.peakfocus.core.mode.ModeGlyph
import com.flint.peakfocus.core.mode.ModeKind
import com.flint.peakfocus.core.model.AppRef
import com.flint.peakfocus.core.model.BlockTargets
import com.flint.peakfocus.core.model.DomainRef
import com.flint.peakfocus.core.model.StorageFailure
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Test

class ModeCodecTest {

    private val mode = Mode(
        id = "mode_custom",
        name = "Sleep | 8h, ~50% done",
        glyph = ModeGlyph.CUSTOM,
        targets = BlockTargets(
            apps = setOf(AppRef("com.example.app", "Example, Inc~")),
            domains = setOf(DomainRef("example.com")),
        ),
        durationMinutes = 45,
        breakLevel = ModeBreakLevel.HARDER,
        kind = ModeKind.CUSTOM,
        templateId = "study",
    )

    private fun line(
        id: String = "mode_custom",
        name: String = "Deep work",
        glyph: String = "CUSTOM",
        duration: String = "45",
        breakLevel: String = "EASY",
        allowListMode: String = "false",
        apps: String = "com.example.app",
        domains: String = "",
        kind: String = "CUSTOM",
        templateId: String = "",
    ): String = listOf(
        id, name, glyph, duration, breakLevel, allowListMode, apps, domains, kind, templateId,
    ).joinToString("|")

    private fun reasonOf(encoded: String): StorageFailure? = try {
        StrictPrefsCodec.modes(encoded)
        null
    } catch (error: StorageUnavailableException) {
        error.reason
    }

    @Test
    fun `round trip preserves every field`() {
        val decoded = StrictPrefsCodec.modes(PrefsCodec.encodeModes(listOf(mode)))

        assertEquals(listOf(mode), decoded)
    }

    @Test
    fun `delimiters stay inside one record`() {
        val withDelimiters = mode.copy(name = "Line two|comma,tilde~percent%")
        val encoded = PrefsCodec.encodeModes(listOf(withDelimiters, withDelimiters.copy(id = "mode_two")))

        assertEquals(2, encoded.split('\n').size)
        assertEquals(
            listOf("Line two|comma,tilde~percent%", "Line two|comma,tilde~percent%"),
            StrictPrefsCodec.modes(encoded).map { it.name },
        )
    }

    @Test
    fun `duplicate ids are corrupt`() {
        val encoded = PrefsCodec.encodeModes(listOf(mode, mode.copy(name = "Second")))

        assertEquals(StorageFailure.CORRUPT, reasonOf(encoded))
    }

    @Test
    fun `an unknown glyph is an unsupported version`() {
        assertEquals(StorageFailure.UNSUPPORTED_VERSION, reasonOf(line(glyph = "UNKNOWN")))
    }

    @Test
    fun `an unknown break level is an unsupported version`() {
        assertEquals(StorageFailure.UNSUPPORTED_VERSION, reasonOf(line(breakLevel = "HARDCORE")))
    }

    @Test
    fun `allow list targets are an unsupported version`() {
        assertEquals(StorageFailure.UNSUPPORTED_VERSION, reasonOf(line(allowListMode = "true")))
    }

    @Test
    fun `an unknown kind is an unsupported version`() {
        assertEquals(StorageFailure.UNSUPPORTED_VERSION, reasonOf(line(kind = "TEMPLATE")))
    }

    @Test
    fun `a duration above the ceiling is corrupt`() {
        assertEquals(StorageFailure.CORRUPT, reasonOf(line(duration = "1441")))
    }

    @Test
    fun `a duration off the step is corrupt`() {
        assertEquals(StorageFailure.CORRUPT, reasonOf(line(duration = "7")))
    }

    @Test
    fun `a blank name is corrupt`() {
        assertEquals(StorageFailure.CORRUPT, reasonOf(line(name = "")))
    }

    @Test
    fun `a name at the scalar limit decodes`() {
        val name = "a".repeat(Mode.MAX_NAME_SCALARS)

        assertEquals(1, PrefsCodec.decodeModes(line(name = name)).size)
        assertEquals(1, StrictPrefsCodec.modes(line(name = name)).size)
    }

    @Test
    fun `a name over the scalar limit is corrupt`() {
        assertEquals(
            StorageFailure.CORRUPT,
            reasonOf(line(name = "a".repeat(Mode.MAX_NAME_SCALARS + 1))),
        )
    }

    @Test
    fun `a control character in the name is corrupt`() {
        assertEquals(StorageFailure.CORRUPT, reasonOf(line(name = "Bad\u0007")))
    }

    @Test
    fun `a built-in row with an unknown template is corrupt`() {
        assertEquals(
            StorageFailure.CORRUPT,
            reasonOf(line(id = "mode_study", glyph = "STUDY", kind = "BUILT_IN", templateId = "unknown")),
        )
    }

    @Test
    fun `a custom row with a reserved id is corrupt`() {
        assertEquals(StorageFailure.CORRUPT, reasonOf(line(id = "mode_study")))
    }

    @Test
    fun `a custom row with an unknown template is corrupt`() {
        assertEquals(StorageFailure.CORRUPT, reasonOf(line(templateId = "unknown")))
    }

    @Test
    fun `a valid built-in row decodes`() {
        val decoded = StrictPrefsCodec.modes(
            line(id = "mode_study", glyph = "STUDY", kind = "BUILT_IN", templateId = "study"),
        )

        assertEquals(1, decoded.size)
        assertEquals("mode_study", decoded.single().id)
    }

    @Test
    fun `an extra field is an unsupported version`() {
        assertEquals(StorageFailure.UNSUPPORTED_VERSION, reasonOf(line() + "|extra"))
    }

    @Test
    fun `a missing field is corrupt`() {
        assertEquals(StorageFailure.CORRUPT, reasonOf(line().substringBeforeLast('|')))
    }

    @Test
    fun `lenient decoding skips a malformed row without losing the valid one`() {
        val valid = line()
        val decoded = PrefsCodec.decodeModes("$valid\nbroken")

        assertEquals(1, decoded.size)
    }

    @Test
    fun `strict decoding throws storage unavailable`() {
        assertThrows(StorageUnavailableException::class.java) {
            StrictPrefsCodec.modes(line(duration = "0"))
        }
    }
}
