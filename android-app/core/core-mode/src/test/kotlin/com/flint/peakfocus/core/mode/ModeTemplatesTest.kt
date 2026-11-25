package com.flint.peakfocus.core.mode

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class ModeTemplatesTest {

    @Test
    fun `six built-in modes are defined`() {
        assertEquals(6, MODE_TEMPLATES.size)
    }

    @Test
    fun `built-in identities and names are stable`() {
        assertEquals(
            listOf("mode_study", "mode_work", "mode_gym", "mode_sleep", "mode_reading", "mode_detox"),
            MODE_TEMPLATES.map { it.modeId },
        )
        assertEquals(
            listOf("Study", "Work", "Gym", "Sleep", "Reading", "Digital Detox"),
            MODE_TEMPLATES.map { it.name },
        )
        assertEquals(
            listOf("study", "work", "gym", "sleep", "reading", "detox"),
            MODE_TEMPLATES.map { it.templateId },
        )
    }

    @Test
    fun `default durations match the approved presets`() {
        assertEquals(
            listOf(120, 90, 60, 480, 45, 120),
            MODE_TEMPLATES.map { it.defaultDurationMinutes },
        )
    }

    @Test
    fun `each default appears among its own options`() {
        MODE_TEMPLATES.forEach { template ->
            assertTrue(template.name, template.defaultDurationMinutes in template.durationOptions)
        }
    }

    @Test
    fun `every duration respects the mode bounds and step`() {
        MODE_TEMPLATES.forEach { template ->
            (template.durationOptions + template.defaultDurationMinutes).forEach { minutes ->
                assertTrue("${template.name}: $minutes", minutes in Mode.MIN_DURATION_MINUTES..Mode.MAX_DURATION_MINUTES)
                assertEquals("${template.name}: $minutes", 0, minutes % Mode.DURATION_STEP_MINUTES)
            }
        }
    }

    @Test
    fun `essential categories are never suggested`() {
        val never = setOf(
            ModeAppCategory.AUDIO,
            ModeAppCategory.PRODUCTIVITY,
            ModeAppCategory.MAPS,
            ModeAppCategory.ACCESSIBILITY,
            ModeAppCategory.MESSAGING,
            ModeAppCategory.UNKNOWN,
        )
        MODE_TEMPLATES.forEach { template ->
            assertTrue(template.name, template.suggestedCategories.none { it in never })
        }
    }

    @Test
    fun `detox broadens suggestions beyond feeds`() {
        val detox = MODE_TEMPLATES.first { it.templateId == "detox" }
        assertTrue(ModeAppCategory.NEWS in detox.suggestedCategories)
        assertTrue(ModeAppCategory.SHOPPING in detox.suggestedCategories)

        val study = MODE_TEMPLATES.first { it.templateId == "study" }
        assertTrue(ModeAppCategory.NEWS !in study.suggestedCategories)
        assertTrue(ModeAppCategory.SHOPPING !in study.suggestedCategories)
    }

    @Test
    fun `templates use distinct glyphs`() {
        assertEquals(MODE_TEMPLATES.size, MODE_TEMPLATES.map { it.glyph }.distinct().size)
    }
}
