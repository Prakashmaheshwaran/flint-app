package com.flint.peakfocus.core.mode

/**
 * A built-in mode definition.
 *
 * Templates are seeded into [Mode] rows once. The row is user-owned afterwards, so edits to the
 * name, duration, break level, or selection survive every later seed.
 *
 * Suggested categories describe what a mode typically asks to rest; they are proposals, never
 * automatic selections.
 */
data class ModeTemplate(
    val templateId: String,
    val modeId: String,
    val name: String,
    val glyph: ModeGlyph,
    val defaultDurationMinutes: Int,
    val durationOptions: List<Int>,
    val suggestedCategories: List<ModeAppCategory>,
    val breakLevel: ModeBreakLevel = ModeBreakLevel.EASY,
)

val MODE_TEMPLATES: List<ModeTemplate> = listOf(
    ModeTemplate(
        templateId = "study",
        modeId = "mode_study",
        name = "Study",
        glyph = ModeGlyph.STUDY,
        defaultDurationMinutes = 120,
        durationOptions = listOf(45, 60, 90, 120),
        suggestedCategories = listOf(
            ModeAppCategory.SOCIAL,
            ModeAppCategory.VIDEO,
            ModeAppCategory.GAMES,
        ),
    ),
    ModeTemplate(
        templateId = "work",
        modeId = "mode_work",
        name = "Work",
        glyph = ModeGlyph.WORK,
        defaultDurationMinutes = 90,
        durationOptions = listOf(45, 60, 90, 120),
        suggestedCategories = listOf(
            ModeAppCategory.SOCIAL,
            ModeAppCategory.VIDEO,
            ModeAppCategory.GAMES,
        ),
    ),
    ModeTemplate(
        templateId = "gym",
        modeId = "mode_gym",
        name = "Gym",
        glyph = ModeGlyph.GYM,
        defaultDurationMinutes = 60,
        durationOptions = listOf(30, 45, 60, 90),
        suggestedCategories = listOf(
            ModeAppCategory.SOCIAL,
            ModeAppCategory.VIDEO,
            ModeAppCategory.GAMES,
        ),
    ),
    ModeTemplate(
        templateId = "sleep",
        modeId = "mode_sleep",
        name = "Sleep",
        glyph = ModeGlyph.SLEEP,
        defaultDurationMinutes = 480,
        durationOptions = listOf(420, 480),
        suggestedCategories = listOf(
            ModeAppCategory.SOCIAL,
            ModeAppCategory.VIDEO,
            ModeAppCategory.GAMES,
        ),
    ),
    ModeTemplate(
        templateId = "reading",
        modeId = "mode_reading",
        name = "Reading",
        glyph = ModeGlyph.READING,
        defaultDurationMinutes = 45,
        durationOptions = listOf(20, 30, 45, 60),
        suggestedCategories = listOf(
            ModeAppCategory.SOCIAL,
            ModeAppCategory.VIDEO,
            ModeAppCategory.GAMES,
        ),
    ),
    ModeTemplate(
        templateId = "detox",
        modeId = "mode_detox",
        name = "Digital Detox",
        glyph = ModeGlyph.DETOX,
        defaultDurationMinutes = 120,
        durationOptions = listOf(60, 120, 180, 240),
        suggestedCategories = listOf(
            ModeAppCategory.SOCIAL,
            ModeAppCategory.VIDEO,
            ModeAppCategory.GAMES,
            ModeAppCategory.NEWS,
            ModeAppCategory.SHOPPING,
        ),
    ),
)
