package com.flint.peakfocus.core.mode

import com.flint.peakfocus.core.model.AppRef
import com.flint.peakfocus.core.model.BlockTargets
import com.flint.peakfocus.core.model.DomainRef
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class ModeValidationTest {

    private val protectedPackages = ModeProtectedApps.floor("com.flint.peakfocus")

    private fun mode(
        id: String = "mode_custom",
        name: String = "Deep work",
        glyph: ModeGlyph = ModeGlyph.CUSTOM,
        apps: Set<AppRef> = setOf(AppRef("com.example.app")),
        domains: Set<DomainRef> = emptySet(),
        durationMinutes: Int = 45,
        breakLevel: ModeBreakLevel = ModeBreakLevel.EASY,
        kind: ModeKind = ModeKind.CUSTOM,
        templateId: String? = null,
        allowListMode: Boolean = false,
    ) = Mode(
        id = id,
        name = name,
        glyph = glyph,
        targets = BlockTargets(apps = apps, domains = domains, allowListMode = allowListMode),
        durationMinutes = durationMinutes,
        breakLevel = breakLevel,
        kind = kind,
        templateId = templateId,
    )

    @Test
    fun `valid mode passes`() {
        assertNull(ModeValidation.validate(mode(), protectedPackages))
    }

    @Test
    fun `blank id is rejected`() {
        assertEquals(ModeError.ID_INVALID, ModeValidation.validate(mode(id = " "), protectedPackages))
    }

    @Test
    fun `blank name is rejected`() {
        assertEquals(ModeError.NAME_EMPTY, ModeValidation.validate(mode(name = " "), protectedPackages))
    }

    @Test
    fun `name at the scalar limit is accepted`() {
        assertNull(ModeValidation.validate(mode(name = "a".repeat(Mode.MAX_NAME_SCALARS)), protectedPackages))
    }

    @Test
    fun `name over the scalar limit is rejected`() {
        assertEquals(
            ModeError.NAME_TOO_LONG,
            ModeValidation.validate(mode(name = "a".repeat(Mode.MAX_NAME_SCALARS + 1)), protectedPackages),
        )
    }

    @Test
    fun `control characters are rejected`() {
        assertEquals(
            ModeError.NAME_CONTROL_CHARS,
            ModeValidation.validate(mode(name = "Deep\u0007work"), protectedPackages),
        )
    }

    @Test
    fun `duration below the floor is rejected`() {
        assertEquals(ModeError.DURATION_RANGE, ModeValidation.validate(mode(durationMinutes = 4), protectedPackages))
    }

    @Test
    fun `duration above the ceiling is rejected`() {
        assertEquals(ModeError.DURATION_RANGE, ModeValidation.validate(mode(durationMinutes = 1441), protectedPackages))
    }

    @Test
    fun `duration must use the five minute step`() {
        assertEquals(ModeError.DURATION_STEP, ModeValidation.validate(mode(durationMinutes = 7), protectedPackages))
    }

    @Test
    fun `longest supported duration is accepted`() {
        assertNull(ModeValidation.validate(mode(durationMinutes = 1440), protectedPackages))
    }

    @Test
    fun `allow list targets are rejected until the session path supports them`() {
        assertEquals(
            ModeError.ALLOWLIST_UNSUPPORTED,
            ModeValidation.validate(mode(allowListMode = true), protectedPackages),
        )
    }

    @Test
    fun `blank package is rejected`() {
        assertEquals(
            ModeError.PACKAGE_INVALID,
            ModeValidation.validate(mode(apps = setOf(AppRef(" "))), protectedPackages),
        )
    }

    @Test
    fun `protected package is rejected`() {
        assertEquals(
            ModeError.PACKAGE_PROTECTED,
            ModeValidation.validate(mode(apps = setOf(AppRef("com.android.dialer"))), protectedPackages),
        )
    }

    @Test
    fun `blank domain is rejected`() {
        assertEquals(
            ModeError.DOMAIN_INVALID,
            ModeValidation.validate(mode(domains = setOf(DomainRef(" "))), protectedPackages),
        )
    }

    @Test
    fun `built-in mode requires a template identity`() {
        assertEquals(
            ModeError.TEMPLATE_MISSING,
            ModeValidation.validate(mode(kind = ModeKind.BUILT_IN, templateId = null), protectedPackages),
        )
    }

    @Test
    fun `built-in mode with a template is accepted`() {
        assertNull(
            ModeValidation.validate(
                mode(
                    id = "mode_study",
                    kind = ModeKind.BUILT_IN,
                    templateId = "study",
                    glyph = ModeGlyph.STUDY,
                ),
                protectedPackages,
            ),
        )
    }

    @Test
    fun `built-in mode with an unknown template is rejected`() {
        assertEquals(
            ModeError.TEMPLATE_INVALID,
            ModeValidation.validate(
                mode(
                    id = "mode_study",
                    kind = ModeKind.BUILT_IN,
                    templateId = "unknown",
                    glyph = ModeGlyph.STUDY,
                ),
                protectedPackages,
            ),
        )
    }

    @Test
    fun `built-in mode must match its template identity`() {
        assertEquals(
            ModeError.TEMPLATE_INVALID,
            ModeValidation.validate(
                mode(
                    id = "mode_work",
                    kind = ModeKind.BUILT_IN,
                    templateId = "study",
                    glyph = ModeGlyph.WORK,
                ),
                protectedPackages,
            ),
        )
    }

    @Test
    fun `custom mode cannot use a reserved built-in id`() {
        assertEquals(
            ModeError.RESERVED_ID,
            ModeValidation.validate(mode(id = "mode_study"), protectedPackages),
        )
    }

    @Test
    fun `custom mode may reference a known template`() {
        assertNull(ModeValidation.validate(mode(templateId = "study"), protectedPackages))
    }

    @Test
    fun `custom mode with an unknown template is rejected`() {
        assertEquals(
            ModeError.TEMPLATE_INVALID,
            ModeValidation.validate(mode(templateId = "unknown"), protectedPackages),
        )
    }

    @Test
    fun `name length counts unicode scalar values`() {
        assertNull(
            ModeValidation.validate(
                mode(name = "\uD83D\uDE00".repeat(Mode.MAX_NAME_SCALARS)),
                protectedPackages,
            ),
        )
        assertEquals(
            ModeError.NAME_TOO_LONG,
            ModeValidation.validate(
                mode(name = "\uD83D\uDE00".repeat(Mode.MAX_NAME_SCALARS + 1)),
                protectedPackages,
            ),
        )
    }

    @Test
    fun `a mode may be stored before its apps are chosen`() {
        assertNull(ModeValidation.validate(mode(apps = emptySet(), domains = emptySet()), protectedPackages))
    }
}
