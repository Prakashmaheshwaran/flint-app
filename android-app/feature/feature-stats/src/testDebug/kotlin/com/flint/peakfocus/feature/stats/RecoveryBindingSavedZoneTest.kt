package com.flint.peakfocus.feature.stats

import com.flint.peakfocus.core.history.FocusHistoryBridge
import com.flint.peakfocus.core.history.RecoveryProtectionSelection
import com.flint.peakfocus.core.history.StreakRecoveryPolicy
import com.flint.peakfocus.core.model.AccessClockStamp
import com.flint.peakfocus.core.model.ActiveRulesHolder
import com.flint.peakfocus.core.model.AppRef
import com.flint.peakfocus.core.model.BlockRule
import com.flint.peakfocus.core.model.BlockTargets
import com.flint.peakfocus.core.model.RuleRuntime
import com.flint.peakfocus.core.model.Schedule
import com.flint.peakfocus.core.model.StorageState
import java.time.LocalDate
import java.time.ZoneId
import java.util.TimeZone
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment

/**
 * The bind must freeze the bind-time selection's policy verbatim. Recomputing it in the device
 * zone re-evaluates a rule's saved occurrence zone differently, which makes an unchanged
 * schedule look edited and denies recovery at commit (human review on PR #275).
 */
@RunWith(RobolectricTestRunner::class)
class RecoveryBindingSavedZoneTest {
    private val tokyo = ZoneId.of("Asia/Tokyo")
    private val deviceZone = ZoneId.of("UTC")
    private val day = LocalDate.of(2026, 12, 7)
    // 16:00 UTC is 01:00 the next day in Tokyo: the 00:00-02:00 window is active only in the
    // rule's saved zone, never in the device zone.
    private val instant = day.atTime(16, 0).atZone(deviceZone).toInstant().toEpochMilli()
    private val stamp = AccessClockStamp(instant, 10_000L, "boot")

    /** Saved occurrence zone per rule, exactly as the selection and the commit derive it. */
    private val zoneForRule: (BlockRule) -> ZoneId = { rule ->
        if (rule.id == "zoned") tokyo else deviceZone
    }

    private fun rule(id: String, apps: Set<String>, schedule: Schedule? = null) = BlockRule(
        id = id,
        name = id,
        targets = BlockTargets(apps = apps.mapTo(mutableSetOf()) { AppRef(it) }, allowListMode = false),
        schedule = schedule,
    )

    @Test fun bindFreezesTheSavedZoneSelectionNotTheDeviceZoneRecompute() = runBlocking {
        val previousZone = TimeZone.getDefault()
        TimeZone.setDefault(TimeZone.getTimeZone("UTC"))
        val context = RuntimeEnvironment.getApplication()
        // Production creates this directory when the history store opens; the guard's atomic
        // profile write fails closed (retryable null) without it.
        java.io.File(context.filesDir, "focus-history").mkdirs()
        FocusHistoryBridge.configureEnforcementProbe { true }
        val base = rule("base", setOf("com.base"))
        val zoned = rule("zoned", setOf("com.zoned"), Schedule(emptySet(), 0, 2 * 60))
        try {
            ActiveRulesHolder.configureProjection(
                projectAt = { rules, at ->
                    rules.map { published ->
                        if (published.id == "zoned") {
                            published.copy(runtime = RuleRuntime("occ", at, null, null, tokyo.id, at))
                        } else {
                            published
                        }
                    }
                },
                clock = { stamp },
            )
            ActiveRulesHolder.publishEdition(
                ActiveRulesHolder.SOURCE_DATASTORE,
                durable = listOf(base, zoned),
                enforcement = listOf(base, zoned),
                revision = "saved-zone",
            )
            val challenge = StreakRecoveryPolicy.Challenge(
                missedDay = day.minusDays(1),
                recoveryDay = day,
                baselineMinutes = 30,
                requiredMinutes = 40,
                requiredFocusedMs = 40 * 60_000L,
            )
            val view = (ActiveRulesHolder.dataStoreView() as StorageState.Ready).value
            val selection = requireNotNull(
                FocusHistoryBridge.recoveryBindingSelection(view, challenge),
            ) { "the complete saved configuration must be selectable for the challenge day" }
            // The selection evaluates the complete configuration in the saved zone, so the
            // zoned rule is part of the frozen digest even though the device zone is not in
            // its window.
            assertEquals(
                RecoveryProtectionSelection.completeDefinitionFingerprint(
                    view.durable, instant, deviceZone, zoneForRule = zoneForRule,
                ),
                selection.established.definitionFingerprint,
            )

            val result = FocusHistoryBridge.bindRecoveryProtectionOnIo(context, challenge)
            val profile = requireNotNull(result.profile) {
                "the saved-zone selection must be representable and freezeable"
            }
            // The bind must freeze exactly that selection: the device-zone recompute would
            // drop the zoned rule from the digest and deny recovery for an unchanged schedule.
            assertEquals(selection.established.definitionFingerprint, profile.definitionFingerprint)
            assertEquals(selection.established.packages, profile.packageNames)
            // Commit validates the frozen digest in the saved zone: it must accept the bind.
            assertTrue(
                RecoveryProtectionSelection.matches(
                    profile.definitionRuleIds,
                    profile.definitionFingerprint,
                    profile.fingerprint,
                    profile.allowListMode,
                    view.durable,
                    selection.stamp.wallEpochMs,
                    deviceZone,
                    zoneForRule = zoneForRule,
                ),
            )
        } finally {
            TimeZone.setDefault(previousZone)
            FocusHistoryBridge.configureEnforcementProbe { false }
            ActiveRulesHolder.publishState(ActiveRulesHolder.SOURCE_DATASTORE, StorageState.Loading)
            ActiveRulesHolder.configureProjection({ rules -> rules })
        }
    }
}
