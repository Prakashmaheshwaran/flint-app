package com.flint.peakfocus.core.mode

import com.flint.peakfocus.core.model.BlockTargets

/**
 * Creates the built-in modes that are missing.
 *
 * Matching is by stable [Mode.id], and rows are never replaced, so an edited built-in survives every
 * reseed. A custom row that holds a reserved built-in id is reported by [conflicts] and blocks
 * insertion until it is repaired; validation rejects such rows at write time.
 */
object ModeSeed {

    fun missing(existing: List<Mode>): List<Mode> {
        val present = existing
            .filter { it.kind == ModeKind.BUILT_IN }
            .mapTo(mutableSetOf()) { it.id }
        val blocked = conflicts(existing).toSet()
        return MODE_TEMPLATES
            .filterNot { present.contains(it.modeId) }
            .filterNot { blocked.contains(it.modeId) }
            .map { it.toMode() }
    }

    /** Custom rows holding a reserved built-in id. These prevent insertion until repaired. */
    fun conflicts(existing: List<Mode>): List<String> =
        existing.asSequence()
            .filter { it.kind == ModeKind.CUSTOM }
            .map { it.id }
            .filter { id -> MODE_TEMPLATES.any { it.modeId == id } }
            .distinct()
            .toList()

    private fun ModeTemplate.toMode(): Mode = Mode(
        id = modeId,
        name = name,
        glyph = glyph,
        targets = BlockTargets(),
        durationMinutes = defaultDurationMinutes,
        breakLevel = breakLevel,
        kind = ModeKind.BUILT_IN,
        templateId = templateId,
    )
}
