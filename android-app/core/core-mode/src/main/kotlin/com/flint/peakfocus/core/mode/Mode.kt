package com.flint.peakfocus.core.mode

import com.flint.peakfocus.core.model.BlockTargets

/** Mark shown for a mode. The set is fixed so every surface renders the same vocabulary. */
enum class ModeGlyph { STUDY, WORK, GYM, SLEEP, READING, DETOX, CUSTOM }

/** Built-ins are seeded once and keep their identity; custom modes are owned by the user. */
enum class ModeKind { BUILT_IN, CUSTOM }

/**
 * Break levels a mode may use. HARDCORE is intentionally absent: it requires an explicit
 * in-app commitment, and a stored mode must never be able to commit on the user's behalf.
 */
enum class ModeBreakLevel { EASY, HARDER }

/**
 * A reusable focus configuration: what rests, for how long, and how hard it is to stop.
 *
 * A mode owns its targets instead of referencing a saved [com.flint.peakfocus.core.model.AppGroup].
 * Deleting a group must never silently break a mode, and built-in modes must not create entries
 * in the rule editor's group list.
 */
data class Mode(
    val id: String,
    val name: String,
    val glyph: ModeGlyph,
    val targets: BlockTargets = BlockTargets(),
    val durationMinutes: Int,
    val breakLevel: ModeBreakLevel = ModeBreakLevel.EASY,
    val kind: ModeKind = ModeKind.CUSTOM,
    val templateId: String? = null,
) {

    /**
     * A mode can be stored and edited before its apps are chosen. Starting it then would enforce
     * nothing, so readiness is explicit rather than inferred from persistence.
     */
    val isReadyToStart: Boolean
        get() = targets.apps.isNotEmpty() || targets.domains.isNotEmpty()

    /** Built-ins carry stable ids used by seeding, so only custom modes may be removed. */
    val canDelete: Boolean
        get() = kind == ModeKind.CUSTOM

    companion object {
        const val MAX_NAME_SCALARS = 40
        const val MIN_DURATION_MINUTES = 5
        const val MAX_DURATION_MINUTES = 1440
        const val DURATION_STEP_MINUTES = 5
    }
}
