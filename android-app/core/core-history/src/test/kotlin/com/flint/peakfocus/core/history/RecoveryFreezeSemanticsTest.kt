package com.flint.peakfocus.core.history

import com.flint.peakfocus.blocking.engine.RuleClockProjection
import com.flint.peakfocus.core.model.AccessClockStamp
import com.flint.peakfocus.core.model.ActiveRulesHolder
import com.flint.peakfocus.core.model.AppRef
import com.flint.peakfocus.core.model.BlockRule
import com.flint.peakfocus.core.model.BlockTargets
import com.flint.peakfocus.core.model.PomodoroPhaseKind
import com.flint.peakfocus.core.model.PomodoroPlan
import com.flint.peakfocus.core.model.RuleRuntime
import com.flint.peakfocus.core.model.Schedule
import java.time.LocalDate
import java.time.ZoneId
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The recovery freeze must describe the *combined blocking policy*, not a union of raw
 * selections. A block-list rule blocks its apps; an allow-list rule blocks everything else,
 * so mixing the two as one block list would invert the user's exceptions (Devin review).
 */
class RecoveryFreezeSemanticsTest {
    private val zone = ZoneId.of("America/New_York")
    private val day = LocalDate.of(2026, 12, 7)

    private fun at(hour: Int, minute: Int = 0): Long =
        day.atTime(hour, minute).atZone(zone).toInstant().toEpochMilli()

    private fun rule(
        id: String,
        apps: Set<String>,
        allowList: Boolean = false,
        schedule: Schedule? = null,
        expiresAt: Long? = null,
    ) = BlockRule(
        id = id,
        name = id,
        targets = BlockTargets(apps = apps.mapTo(mutableSetOf()) { AppRef(it) }, allowListMode = allowList),
        schedule = schedule,
        expiresAtEpochMs = expiresAt,
    )

    /** Sleep: allow list, active 22:30-07:00 (overnight). */
    private fun sleep(apps: Set<String>) = rule(
        "sleep", apps, allowList = true,
        schedule = Schedule(
            daysOfWeek = emptySet(),
            startMinuteOfDay = 22 * 60 + 30,
            endMinuteOfDay = 7 * 60,
        ),
    )

    private fun freeze(rules: List<BlockRule>, atMillis: Long): FocusHistoryBridge.EstablishedProtection =
        requireNotNull(FocusHistoryBridge.establishedProtection(rules, atMillis = atMillis, zone = zone))

    private fun matches(
        view: FocusHistoryBridge.EstablishedProtection,
        rules: List<BlockRule>,
        atMillis: Long = at(12),
    ): Boolean = RecoveryProtectionSelection.matches(
        view.ruleIds,
        view.definitionFingerprint,
        StreakRecoveryProtection.fingerprint(view.packages, view.allowListMode),
        view.allowListMode,
        rules,
        atMillis,
        zone,
    )

    @Test fun blockOnlyRulesUnionIntoABlockList() {
        val (packages, allowList) = FocusHistoryBridge.establishedProtectionPackages(
            listOf(rule("a", setOf("com.social")), rule("b", setOf("com.video"))),
        )
        assertEquals(setOf("com.social", "com.video"), packages.toSet())
        assertFalse(allowList)
    }

    @Test fun allowListWinsOverAUnionOfRawSelections() {
        // Sleep allows Music; another rule blocks Social. The effective policy is
        // "everything except Music" (Social is already outside the allow list), which is an
        // allow-list Timer with Music - never a block list of Music + Social.
        val (packages, allowList) = FocusHistoryBridge.establishedProtectionPackages(
            listOf(rule("sleep", setOf("com.music"), allowList = true), rule("social", setOf("com.social"))),
        )
        assertTrue(allowList)
        assertEquals(listOf("com.music"), packages)
    }

    @Test fun multipleAllowListsIntersect() {
        val (packages, allowList) = FocusHistoryBridge.establishedProtectionPackages(
            listOf(
                rule("a", setOf("com.music", "com.podcasts"), allowList = true),
                rule("b", setOf("com.music", "com.video"), allowList = true),
            ),
        )
        assertTrue(allowList)
        assertEquals(listOf("com.music"), packages)
    }

    @Test fun anExplicitBlockSubtractsFromTheAllowList() {
        val (packages, allowList) = FocusHistoryBridge.establishedProtectionPackages(
            listOf(rule("allow", setOf("com.music", "com.video"), allowList = true), rule("block", setOf("com.video"))),
        )
        assertTrue(allowList)
        assertEquals(listOf("com.music"), packages)
    }

    @Test fun unrepresentablePolicyDeclinesToBind() {
        // The only allowed app is also explicitly blocked: no valid Timer can express this.
        val (packages, allowList) = FocusHistoryBridge.establishedProtectionPackages(
            listOf(rule("allow", setOf("com.music"), allowList = true), rule("block", setOf("com.music"))),
        )
        assertTrue("an empty allow list would block everything, so the caller must decline", allowList)
        assertTrue(packages.isEmpty())
    }

    @Test fun noPermanentRulesIsEmptyBlockList() {
        val (packages, allowList) = FocusHistoryBridge.establishedProtectionPackages(emptyList())
        assertTrue(packages.isEmpty())
        assertFalse(allowList)
    }

    @Test fun daytimeRecoveryExcludesInactiveSleepAllowList() {
        val (packages, allowList) = freeze(
            listOf(rule("social", setOf("com.social")), sleep(setOf("com.music"))), at(12),
        )
        assertEquals(setOf("com.social"), packages.toSet())
        assertFalse(allowList)
    }

    @Test fun emptyInactiveSleepAllowListDoesNotPreventBinding() {
        val (packages, allowList) = freeze(
            listOf(rule("social", setOf("com.social")), sleep(emptySet())), at(12),
        )
        assertFalse("an empty inactive allow list must be excluded, not intersected", packages.isEmpty())
        assertEquals(setOf("com.social"), packages.toSet())
        assertFalse(allowList)
    }

    @Test fun nonemptyInactiveSleepAllowListDoesNotBecomeTheFrozenPolicy() {
        val (packages, allowList) = freeze(
            listOf(rule("social", setOf("com.social")), sleep(setOf("com.music"))), at(12),
        )
        assertFalse("a daytime Timer must not inherit the overnight allow list", allowList)
        assertFalse(packages.contains("com.music"))
    }

    @Test fun activeSleepScheduleIsRespected() {
        val (packages, allowList) = freeze(
            listOf(rule("social", setOf("com.social")), sleep(setOf("com.music"))), at(23),
        )
        assertTrue(allowList)
        assertEquals(listOf("com.music"), packages)
    }

    @Test fun scheduleBoundaryDoesNotInvalidateAStoredFreezeInstant() {
        val rules = listOf(rule("social", setOf("com.social")), sleep(setOf("com.music")))
        val freezeAt = at(6, 50) // still inside the overnight window
        val atFreeze = freeze(rules, freezeAt)
        val afterBoundary = freeze(rules, at(7, 10))
        assertNotEquals("the boundary really changes the live policy", atFreeze, afterBoundary)
        assertEquals("commit re-evaluates the stored instant", atFreeze, freeze(rules, freezeAt))
    }

    @Test fun changedDefinitionAtTheSameInstantStillDiffers() {
        val freezeAt = at(23)
        val before = freeze(listOf(rule("social", setOf("com.social")), sleep(setOf("com.music"))), freezeAt)
        val after = freeze(listOf(rule("social", setOf("com.social")), sleep(setOf("com.podcasts"))), freezeAt)
        assertNotEquals("a genuine selection change must still be detectable", before, after)
    }

    @Test fun expiredRuleDoesNotParticipate() {
        val (packages, allowList) = freeze(
            listOf(rule("social", setOf("com.social"), expiresAt = at(9)), rule("video", setOf("com.video"))),
            at(12),
        )
        assertEquals(setOf("com.video"), packages.toSet())
        assertFalse(allowList)
    }

    // ---- canonical definition fingerprint ------------------------------------------------

    @Test fun changingAnActiveRulesExpiryIsDetectedEvenWhenTheSelectionIsUnchanged() {
        val base = freeze(listOf(rule("social", setOf("com.social"))), at(12))
        val changed = freeze(listOf(rule("social", setOf("com.social"), expiresAt = at(18))), at(12))
        assertEquals("the effective selection is identical", base.packages, changed.packages)
        assertNotEquals("the definition change must still be detected",
            base.definitionFingerprint, changed.definitionFingerprint)
    }

    @Test fun changingAnActiveRulesScheduleIsDetectedAtTheFreezeInstant() {
        val schedule = Schedule(daysOfWeek = emptySet(), startMinuteOfDay = 11 * 60, endMinuteOfDay = 13 * 60)
        val base = freeze(listOf(rule("social", setOf("com.social"))), at(12))
        val changed = freeze(listOf(rule("social", setOf("com.social"), schedule = schedule)), at(12))
        assertEquals("the rule is still active at noon", base.packages, changed.packages)
        assertNotEquals(base.definitionFingerprint, changed.definitionFingerprint)
    }

    @Test fun changingAnActiveRulesTargetIsDetected() {
        val base = freeze(listOf(rule("social", setOf("com.social"))), at(12))
        val changed = freeze(listOf(rule("social", setOf("com.video"))), at(12))
        assertNotEquals(base.packages, changed.packages)
        assertNotEquals(base.definitionFingerprint, changed.definitionFingerprint)
    }

    @Test fun disablingAnActiveRuleIsDetected() {
        val enabled = rule("social", setOf("com.social"))
        val base = freeze(listOf(enabled), at(12))
        val changed = freeze(listOf(enabled.copy(enabled = false)), at(12))
        assertTrue(changed.packages.isEmpty())
        assertNotEquals(base.definitionFingerprint, changed.definitionFingerprint)
    }

    @Test fun crossingAScheduleBoundaryDoesNotChangeTheStoredDefinitionFingerprint() {
        val rules = listOf(rule("social", setOf("com.social")), sleep(setOf("com.music")))
        val freezeAt = at(6, 50)
        val atFreeze = freeze(rules, freezeAt)
        val afterBoundary = freeze(rules, at(7, 10))
        assertNotEquals(atFreeze.packages, afterBoundary.packages)
        assertEquals(atFreeze.definitionFingerprint, freeze(rules, freezeAt).definitionFingerprint)
    }

    @Test fun changingAnInactiveSleepRuleDoesNotChangeTheDaytimeFreeze() {
        val social = rule("social", setOf("com.social"))
        val before = freeze(listOf(social, sleep(setOf("com.music"))), at(12))
        val after = freeze(listOf(social, sleep(setOf("com.podcasts"))), at(12))
        assertEquals(before.packages, after.packages)
        assertEquals("an inactive rule is not part of the frozen policy",
            before.definitionFingerprint, after.definitionFingerprint)
    }

    @Test fun reorderingRulesDoesNotChangeEitherFingerprint() {
        val a = rule("a", setOf("com.a"))
        val b = rule("b", setOf("com.b"))
        val first = freeze(listOf(a, b), at(12))
        val second = freeze(listOf(b, a), at(12))
        assertEquals(first.packages.toSet(), second.packages.toSet())
        assertEquals(first.definitionFingerprint, second.definitionFingerprint)
    }

    // ---- runtime enforcement view vs durable definitions --------------------------------

    private val stamp = AccessClockStamp(at(12), 10_000L, "boot")

    @Test fun pomodoroRestPhaseIsNotInTheEffectiveFreezeSelection() {
        val plan = PomodoroPlan(focusMinutes = 25, restMinutes = 5, rounds = 4)
        val elapsed = 25 * 60_000L + 60_000L // one minute into the first rest
        val remaining = plan.totalMs - elapsed
        val rule = BlockRule(
            id = "pomo", name = "Pomodoro",
            targets = BlockTargets(apps = setOf(AppRef("com.example"))),
            pomodoro = plan,
            runtime = RuleRuntime("occ", stamp, remaining, stamp.wallEpochMs + remaining, zone.id, stamp),
        )
        val projected = RuleClockProjection.project(rule, stamp)
        assertEquals(PomodoroPhaseKind.REST, projected.runtime!!.evaluation!!.phase!!.kind)
        assertTrue(RecoveryProtectionSelection.effectiveRuleIds(listOf(projected), stamp, zone).isEmpty())
    }

    @Test fun savedOccurrenceZoneDrivesTheEffectiveSelection() {
        // 01:00 in Tokyo is 16:00 the previous day in UTC; the 00:00-02:00 window is active
        // only in the rule's saved zone.
        val instant = LocalDate.of(2026, 12, 7).atTime(16, 0)
            .atZone(ZoneId.of("UTC")).toInstant().toEpochMilli()
        val at = AccessClockStamp(instant, 5_000L, "boot")
        val schedule = Schedule(daysOfWeek = emptySet(), startMinuteOfDay = 0, endMinuteOfDay = 2 * 60)
        val withRuntime = BlockRule(
            id = "zoned", name = "Zoned", targets = BlockTargets(apps = setOf(AppRef("com.example"))),
            schedule = schedule,
            runtime = RuleRuntime("occ", at, null, null, "Asia/Tokyo", at),
        )
        val projected = RuleClockProjection.project(withRuntime, at)
        assertTrue(projected.runtime!!.evaluation!!.active)
        assertTrue(RecoveryProtectionSelection.effectiveRuleIds(listOf(projected), at, ZoneId.of("UTC"))
            .contains("zoned"))
        // Without runtime the same definition is evaluated in the device zone and is inactive.
        assertTrue(
            RecoveryProtectionSelection.effectiveRuleIds(
                listOf(withRuntime.copy(runtime = null)), at, ZoneId.of("UTC"),
            ).isEmpty(),
        )
    }

    @Test fun stopAtOccurrenceEndIsNotEnforced() {
        val schedule = Schedule(daysOfWeek = emptySet(), startMinuteOfDay = 11 * 60, endMinuteOfDay = 13 * 60)
        val base = BlockRule(
            id = "queued", name = "Queued",
            targets = BlockTargets(apps = setOf(AppRef("com.example"))), schedule = schedule,
        )
        val stopping = base.copy(
            runtime = RuleRuntime("inactive", stamp, null, null, zone.id, stamp, stopAtOccurrenceEnd = true),
        )
        val projected = RuleClockProjection.project(stopping, stamp)
        assertFalse(projected.runtime!!.evaluation!!.active)
        assertTrue(RecoveryProtectionSelection.effectiveRuleIds(listOf(projected), stamp, zone).isEmpty())
    }

    @Test fun projectedExpiryNeverEntersTheDefinitionFingerprint() {
        val schedule = Schedule(daysOfWeek = emptySet(), startMinuteOfDay = 11 * 60, endMinuteOfDay = 13 * 60)
        val raw = BlockRule(
            id = "r", name = "R",
            targets = BlockTargets(apps = setOf(AppRef("com.example"))), schedule = schedule,
        )
        val firstStamp = AccessClockStamp(at(12), 10_000L, "boot")
        val nextDayStamp = AccessClockStamp(at(12) + 86_400_000L, 10_000L + 86_400_000L, "boot")
        // A spent occurrence (remaining 0) falls through to the schedule branch, which is where
        // the projection overwrites expiresAtEpochMs with the next occurrence's end.
        val first = RuleClockProjection.project(
            raw.copy(runtime = RuleRuntime("o1", firstStamp, 0L, firstStamp.wallEpochMs, zone.id, firstStamp)), firstStamp,
        )
        val next = RuleClockProjection.project(
            raw.copy(runtime = RuleRuntime("o2", nextDayStamp, 0L, nextDayStamp.wallEpochMs, zone.id, nextDayStamp)), nextDayStamp,
        )
        assertNotEquals("the projected expiry moves with the occurrence",
            first.expiresAtEpochMs, next.expiresAtEpochMs)
        val ids = setOf("r")
        assertEquals(
            "the durable digest ignores the projected expiry",
            StreakRecoveryProtection.definitionFingerprint(listOf(raw)),
            RecoveryProtectionSelection.definitionFingerprint(listOf(raw), ids),
        )
    }

    @Test fun selectionMatchingRejectsLegacyEmptyAndChangedDefinitions() {
        val raw = listOf(rule("a", setOf("com.a")))
        val ids = setOf("a")
        val definition = RecoveryProtectionSelection.definitionFingerprint(raw, ids)
        val (packages, allow) = RecoveryProtectionSelection.policy(raw)
        val policy = StreakRecoveryProtection.fingerprint(packages, allow)
        assertTrue(RecoveryProtectionSelection.matches(ids, definition, policy, allow, raw, at(12), zone))
        assertFalse("a legacy empty digest cannot match",
            RecoveryProtectionSelection.matches(ids, "", policy, allow, raw, at(12), zone))
        assertFalse("a changed target must not match",
            RecoveryProtectionSelection.matches(ids, definition, policy, allow, listOf(rule("a", setOf("com.b"))), at(12), zone))
        assertFalse("a missing frozen rule must not match",
            RecoveryProtectionSelection.matches(emptySet(), definition, policy, allow, raw, at(12), zone))
    }

    // ---- temporary session rules ---------------------------------------------------------

    private fun sessionRule(id: String, apps: Set<String>) = rule(
        BlockRule.SESSION_ID_PREFIX + id, apps,
    )

    @Test fun activeSessionRulesAreExcludedFromTheFreeze() {
        val permanent = rule("permanent", setOf("com.social"))
        val session = sessionRule("timer-1", setOf("com.video"))
        val stamp = AccessClockStamp(at(12), 10_000L, "boot")
        assertEquals(
            setOf("permanent"),
            RecoveryProtectionSelection.effectiveRuleIds(listOf(permanent, session), stamp, zone),
        )
        val view = requireNotNull(
            FocusHistoryBridge.establishedProtection(
                listOf(permanent, session), atMillis = at(12), zone = zone,
            ),
        )
        assertEquals(listOf("permanent"), view.ruleIds)
        assertEquals(setOf("com.social"), view.packages.toSet())
    }

    private fun challengeFor(day: LocalDate) = StreakRecoveryPolicy.Challenge(
        missedDay = day.minusDays(1),
        recoveryDay = day,
        baselineMinutes = 5,
        requiredMinutes = 15,
        requiredFocusedMs = 15 * 60_000L,
    )

    @Test fun aMissingProjectionStampDeclinesTheBind() {
        val r = rule("a", setOf("com.a"))
        val view = ActiveRulesHolder.DataStoreView(durable = listOf(r), projected = listOf(r), at = null)
        assertNull(FocusHistoryBridge.recoveryBindingSelection(view, challengeFor(day)))
    }

    @Test fun theExactProjectionStampIsUsedUnchanged() {
        val stamp = AccessClockStamp(at(12), 10_000L, "boot")
        val r = rule("a", setOf("com.a"))
        val view = ActiveRulesHolder.DataStoreView(listOf(r), listOf(r), stamp)
        val selection = requireNotNull(
            FocusHistoryBridge.recoveryBindingSelection(view, challengeFor(day)),
        )
        assertSame("the captured stamp must not be re-sampled", stamp, selection.stamp)
        // frozenAt is derived from the same stamp, never from a second clock.
        assertEquals(stamp.wallEpochMs, selection.stamp.wallEpochMs)
    }

    @Test fun aWallClockMinuteBoundaryCannotChangeTheSelectionStamp() {
        val lastMs = day.atTime(23, 59, 59, 999_000_000).atZone(zone).toInstant().toEpochMilli()
        val stamp = AccessClockStamp(lastMs, 10_000L, "boot")
        val r = rule("a", setOf("com.a"))
        val view = ActiveRulesHolder.DataStoreView(listOf(r), listOf(r), stamp)
        // Pass the same zone the day was built in: the production caller also derives the
        // challenge and the selection in one zone. Relying on the host default made this pass
        // on an Eastern-time machine and fail on the UTC CI runner.
        // The next civil day's offer is stale and must be declined, not frozen under this stamp.
        assertNull(FocusHistoryBridge.recoveryBindingSelection(view, challengeFor(day.plusDays(1)), zone))
        val selection = requireNotNull(
            FocusHistoryBridge.recoveryBindingSelection(view, challengeFor(day), zone),
        )
        assertEquals(lastMs, selection.stamp.wallEpochMs)
    }

    @Test fun aSessionEndingAfterFreezeCannotBreakTheFrozenDefinition() {
        val permanent = rule("permanent", setOf("com.social"))
        val session = sessionRule("timer-1", setOf("com.video"))
        val view = requireNotNull(
            FocusHistoryBridge.establishedProtection(
                listOf(permanent, session), atMillis = at(12), zone = zone,
            ),
        )
        val policy = StreakRecoveryProtection.fingerprint(view.packages, view.allowListMode)
        // While the Timer runs and after it ends (its rule disappears), the frozen challenge
        // is unchanged because the session rule was never part of it.
        assertTrue(RecoveryProtectionSelection.matches(
            view.ruleIds, view.definitionFingerprint, policy, view.allowListMode,
            listOf(permanent, session), at(12), zone,
        ))
        assertTrue(RecoveryProtectionSelection.matches(
            view.ruleIds, view.definitionFingerprint, policy, view.allowListMode,
            listOf(permanent), at(12), zone,
        ))
    }

    // ---- durable configuration: D1 projected expiry / D2 newly added rules --------------

    @Test fun projectedOccurrenceExpiryIsNotDurableState() {
        val durable = rule("daily", setOf("com.social"), schedule = Schedule(emptySet(), 0, 23 * 60 + 59))
        val projected = durable.copy(expiresAtEpochMs = at(18)) // what RuleClockProjection would add
        val view = freeze(listOf(durable), at(12))
        assertTrue("no durable definition changed", matches(view, listOf(durable)))
        // Proof the source matters: if the projected list were used as durable input, the
        // digest would change with the occurrence end and falsely invalidate the challenge.
        assertNotEquals(
            RecoveryProtectionSelection.completeDefinitionFingerprint(listOf(durable), at(12), zone),
            RecoveryProtectionSelection.completeDefinitionFingerprint(listOf(projected), at(12), zone),
        )
    }

    @Test fun addingAnAlwaysOnRuleInvalidatesTheCompleteConfiguration() {
        val instagram = rule("instagram", setOf("com.instagram"))
        val view = freeze(listOf(instagram), at(12))
        val youtube = rule("youtube", setOf("com.youtube"))
        assertTrue(matches(view, listOf(instagram)))
        assertFalse("a new always-on rule must invalidate", matches(view, listOf(instagram, youtube)))
    }

    @Test fun aNewRuleActiveAtTheFreezeInstantIsDetected() {
        val base = rule("base", setOf("com.base"))
        val view = freeze(listOf(base), at(12))
        val noonRule = rule("noon", setOf("com.noon"), schedule = Schedule(emptySet(), 11 * 60, 13 * 60))
        assertFalse(matches(view, listOf(base, noonRule), atMillis = at(12)))
    }

    @Test fun aNewRuleInactiveAtTheFreezeInstantDoesNotInvalidateWhenActiveLater() {
        val base = rule("base", setOf("com.base"))
        val view = freeze(listOf(base), at(12))
        val evening = rule("evening", setOf("com.evening"), schedule = Schedule(emptySet(), 20 * 60, 22 * 60))
        assertTrue("inactive at the freeze instant", matches(view, listOf(base, evening), atMillis = at(12)))
        // Control: the same rule is active at 21:00, proving the schedule is real.
        assertFalse(matches(view, listOf(base, evening), atMillis = at(21)))
    }

    @Test fun anUnchangedSleepRuleCrossingItsBoundaryRemainsValid() {
        val social = rule("social", setOf("com.social"))
        val sleep = sleep(setOf("com.music"))
        val view = freeze(listOf(social, sleep), at(6, 50))
        assertTrue(matches(view, listOf(social, sleep), atMillis = at(6, 50)))
        // Commit later, after the 07:00 boundary, still evaluates the original instant.
        assertTrue(matches(view, listOf(social, sleep), atMillis = at(6, 50)))
    }

    @Test fun editingSleepIsDetectedWhenItChangesTheFreezePolicy() {
        val social = rule("social", setOf("com.social"))
        val view = freeze(listOf(social, sleep(setOf("com.music"))), at(23))
        assertFalse(matches(view, listOf(social, sleep(setOf("com.podcasts"))), atMillis = at(23)))
    }

    @Test fun aNewlyAddedRuleIsEvaluatedInItsSavedZoneAtTheFreezeInstant() {
        // 16:00 UTC is 01:00 in Tokyo. The 00:00-02:00 window is active only in the saved zone.
        val instant = LocalDate.of(2026, 12, 7).atTime(16, 0)
            .atZone(ZoneId.of("UTC")).toInstant().toEpochMilli()
        val tokyo = ZoneId.of("Asia/Tokyo")
        val utc = ZoneId.of("UTC")
        val base = rule("base", setOf("com.base"))
        val zoned = rule("zoned", setOf("com.zoned"), schedule = Schedule(emptySet(), 0, 2 * 60))

        val view = requireNotNull(
            FocusHistoryBridge.establishedProtection(
                listOf(base), atMillis = instant, zone = utc, zoneForRule = { utc },
            ),
        )
        assertTrue(matches(view, listOf(base), atMillis = instant))
        // The same added rule is missed when its saved zone is ignored...
        assertTrue(matches(view, listOf(base, zoned), atMillis = instant))
        // ...and detected when the durable saved zone is used, as the engine does.
        assertFalse(
            RecoveryProtectionSelection.matches(
                view.ruleIds, view.definitionFingerprint,
                StreakRecoveryProtection.fingerprint(view.packages, view.allowListMode),
                view.allowListMode, listOf(base, zoned), instant, utc,
                zoneForRule = { if (it.id == "zoned") tokyo else utc },
            ),
        )
        assertTrue(RecoveryProtectionSelection.definitionActiveIds(listOf(zoned), instant, utc) { tokyo }.contains("zoned"))
        assertTrue(RecoveryProtectionSelection.definitionActiveIds(listOf(zoned), instant, utc) { utc }.isEmpty())
    }

    @Test fun deletingAPreviouslyEffectiveRuleIsDetected() {
        val a = rule("a", setOf("com.a"))
        val b = rule("b", setOf("com.b"))
        val view = freeze(listOf(a, b), at(12))
        assertFalse(matches(view, listOf(a)))
    }
}
