package com.flint.peakfocus.core.mode

import com.flint.peakfocus.core.model.AppRef
import com.flint.peakfocus.core.model.BlockTargets
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class ModeSeedTest {

    @Test
    fun `an empty store receives all six built-ins`() {
        val seeded = ModeSeed.missing(emptyList())

        assertEquals(6, seeded.size)
        assertTrue(seeded.all { it.kind == ModeKind.BUILT_IN })
        assertTrue(seeded.all { it.templateId != null })
        assertTrue(seeded.all { it.targets.apps.isEmpty() && it.targets.domains.isEmpty() })
    }

    @Test
    fun `seeding is idempotent`() {
        val first = ModeSeed.missing(emptyList())

        assertTrue(ModeSeed.missing(first).isEmpty())
    }

    @Test
    fun `only missing built-ins are created`() {
        val existing = ModeSeed.missing(emptyList()).take(3)

        val seeded = ModeSeed.missing(existing)

        assertEquals(
            listOf("mode_sleep", "mode_reading", "mode_detox"),
            seeded.map { it.id },
        )
    }

    @Test
    fun `a user-edited built-in is never replaced`() {
        val editedStudy = ModeSeed.missing(emptyList())
            .first { it.id == "mode_study" }
            .copy(name = "Exam prep", durationMinutes = 30, breakLevel = ModeBreakLevel.HARDER)

        val seeded = ModeSeed.missing(listOf(editedStudy))

        assertTrue(ModeSeed.conflicts(listOf(editedStudy)).isEmpty())
        assertTrue(seeded.none { it.id == "mode_study" })
    }

    @Test
    fun `a reserved custom id is reported as a conflict`() {
        val custom = Mode(
            id = "mode_study",
            name = "My study",
            glyph = ModeGlyph.CUSTOM,
            targets = BlockTargets(apps = setOf(AppRef("com.example.app"))),
            durationMinutes = 30,
            kind = ModeKind.CUSTOM,
        )

        assertEquals(listOf("mode_study"), ModeSeed.conflicts(listOf(custom)))
        assertEquals(
            ModeError.RESERVED_ID,
            ModeValidation.validate(custom, ModeProtectedApps.floor("com.flint.peakfocus")),
        )
    }

    @Test
    fun `an ordinary custom id does not conflict`() {
        val custom = Mode(
            id = "mode_custom_reading",
            name = "Reading nook",
            glyph = ModeGlyph.CUSTOM,
            targets = BlockTargets(),
            durationMinutes = 30,
            kind = ModeKind.CUSTOM,
        )

        assertTrue(ModeSeed.conflicts(listOf(custom)).isEmpty())
        assertEquals(6, ModeSeed.missing(listOf(custom)).size)
    }

    @Test
    fun `built-ins cannot be deleted and custom modes can`() {
        val builtIn = ModeSeed.missing(emptyList()).first()
        val custom = builtIn.copy(id = "mode_custom", kind = ModeKind.CUSTOM, templateId = null)

        assertFalse(builtIn.canDelete)
        assertTrue(custom.canDelete)
    }

    @Test
    fun `a seeded mode is not ready until apps are chosen`() {
        val mode = ModeSeed.missing(emptyList()).first()

        assertFalse(mode.isReadyToStart)
        assertTrue(mode.copy(targets = BlockTargets(apps = setOf(AppRef("com.example.app")))).isReadyToStart)
    }
}
