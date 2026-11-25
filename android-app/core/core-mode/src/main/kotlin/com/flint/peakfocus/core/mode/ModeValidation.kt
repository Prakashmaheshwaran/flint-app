package com.flint.peakfocus.core.mode

/** Rejection reasons for a mode; each maps to a single user-facing correction. */
enum class ModeError {
    ID_INVALID,
    RESERVED_ID,
    NAME_EMPTY,
    NAME_TOO_LONG,
    NAME_CONTROL_CHARS,
    DURATION_RANGE,
    DURATION_STEP,
    ALLOWLIST_UNSUPPORTED,
    PACKAGE_INVALID,
    PACKAGE_PROTECTED,
    DOMAIN_INVALID,
    TEMPLATE_MISSING,
    TEMPLATE_INVALID,
}

/**
 * Structural and safety validation for a mode.
 *
 * Built-in ids are reserved: only the matching built-in template may use one, so a custom mode
 * cannot take a built-in's identity or prevent it from being seeded. A built-in must point at its
 * own template, while a custom mode may keep a template id only as provenance.
 *
 * Allow-list targets are rejected rather than ignored: the session path that would enforce them
 * does not exist yet, and a mode that claims to invert blocking while behaving like a block list
 * would be worse than a refusal.
 *
 * [protectedPackages] must include the enforcement floor plus the device's essential surfaces;
 * a protected package is refused here so an essential app can never enter stored state.
 */
object ModeValidation {

    /** Shared with the strict decoder so a stored name obeys the same rules as a written one. */
    fun nameError(name: String): ModeError? {
        if (name.isBlank()) return ModeError.NAME_EMPTY
        if (name.codePoints().count() > Mode.MAX_NAME_SCALARS) return ModeError.NAME_TOO_LONG
        if (name.any { it < ' ' || it == '\u007F' }) return ModeError.NAME_CONTROL_CHARS
        return null
    }

    fun validate(mode: Mode, protectedPackages: Set<String>): ModeError? {
        if (mode.id.isBlank()) return ModeError.ID_INVALID
        nameError(mode.name)?.let { return it }
        if (mode.durationMinutes !in Mode.MIN_DURATION_MINUTES..Mode.MAX_DURATION_MINUTES) {
            return ModeError.DURATION_RANGE
        }
        if (mode.durationMinutes % Mode.DURATION_STEP_MINUTES != 0) return ModeError.DURATION_STEP
        if (mode.targets.allowListMode) return ModeError.ALLOWLIST_UNSUPPORTED
        if (mode.targets.apps.any { it.packageName.isBlank() }) return ModeError.PACKAGE_INVALID
        if (mode.targets.apps.any { it.packageName in protectedPackages }) return ModeError.PACKAGE_PROTECTED
        if (mode.targets.domains.any { it.domain.isBlank() }) return ModeError.DOMAIN_INVALID
        return templateError(mode)
    }

    private fun templateError(mode: Mode): ModeError? {
        return when (mode.kind) {
            ModeKind.CUSTOM -> when {
                MODE_TEMPLATES.any { it.modeId == mode.id } -> ModeError.RESERVED_ID
                mode.templateId.isNullOrBlank() -> null
                MODE_TEMPLATES.none { it.templateId == mode.templateId } -> ModeError.TEMPLATE_INVALID
                else -> null
            }
            ModeKind.BUILT_IN -> {
                if (mode.templateId.isNullOrBlank()) {
                    ModeError.TEMPLATE_MISSING
                } else {
                    val template = MODE_TEMPLATES.firstOrNull { it.templateId == mode.templateId }
                    if (template == null || template.modeId != mode.id) ModeError.TEMPLATE_INVALID else null
                }
            }
        }
    }
}
