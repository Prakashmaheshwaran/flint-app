package com.flint.peakfocus.core.history

import com.flint.peakfocus.blocking.engine.BlockDecisionEngine
import com.flint.peakfocus.core.model.AccessClockStamp
import com.flint.peakfocus.core.model.BlockRule
import java.time.Instant
import java.time.ZoneId

/**
 * Pure recovery-freeze selection and matching. No I/O and no process state, so the bind-time
 * selection, the commit-time validation and the tests all run the same code.
 *
 * The effective set is chosen with exactly the blocking engine's per-rule gate
 * ([BlockDecisionEngine.isEnforcing]): live occurrence evaluation first, otherwise schedule and
 * expiry. The durable definition digest is computed only over raw (unprojected) rules, so a
 * clock-projected `expiresAtEpochMs` can never leak into it.
 */
object RecoveryProtectionSelection {
    /** Rule ids the engine enforces at [at], for a rule list projected at the same instant. */
    fun effectiveRuleIds(
        rules: List<BlockRule>,
        at: AccessClockStamp,
        zone: ZoneId = ZoneId.systemDefault(),
    ): Set<String> {
        if (at.wallEpochMs < 0) return emptySet()
        val local = Instant.ofEpochMilli(at.wallEpochMs).atZone(zone)
        val engine = BlockDecisionEngine()
        return rules.asSequence()
            // Temporary Timer sessions are not established protection: one running at bind can
            // end mid-challenge and its rule would disappear, falsely failing the frozen set.
            .filter { !it.id.startsWith(BlockRule.SESSION_ID_PREFIX) }
            .filter {
                engine.isEnforcing(
                    it, at.wallEpochMs, zone, local.hour * 60 + local.minute, local.dayOfWeek.value,
                )
            }
            .mapTo(linkedSetOf()) { it.id }
    }

    /**
     * Combined blocking policy: block-list rules union, allow-list rules intersect, explicit
     * blocks subtract. An empty allow list is returned as-is; callers decline to bind it.
     */
    fun policy(rules: List<BlockRule>): Pair<List<String>, Boolean> {
        if (rules.isEmpty()) return emptyList<String>() to false
        val allowRules = rules.filter { it.targets.allowListMode }
        val blocked = rules.filterNot { it.targets.allowListMode }
            .flatMapTo(mutableSetOf()) { rule -> rule.targets.apps.map { it.packageName } }
        if (allowRules.isEmpty()) return blocked.toList() to false
        val allowed = allowRules
            .map { rule -> rule.targets.apps.mapTo(mutableSetOf()) { it.packageName } }
            .reduce { acc, next -> acc.apply { retainAll(next) } }
        allowed.removeAll(blocked)
        return allowed.toList() to true
    }

    /** Canonical definition digest for the frozen rule ids, from raw durable rules only. */
    fun definitionFingerprint(rawRules: List<BlockRule>, effectiveIds: Set<String>): String =
        StreakRecoveryProtection.definitionFingerprint(rawRules.filter { it.id in effectiveIds })

    /**
     * The durable definitions still describe the frozen challenge: every frozen rule exists,
     * its definition digest matches, and its targets still produce the frozen policy. An empty
     * stored digest (legacy profile) never matches.
     */
    fun matches(
        storedRuleIds: Collection<String>,
        storedDefinitionFingerprint: String,
        storedPolicyFingerprint: String,
        storedAllowListMode: Boolean,
        rawRules: List<BlockRule>,
    ): Boolean {
        if (storedRuleIds.isEmpty() || storedDefinitionFingerprint.isEmpty()) return false
        val byId = rawRules.associateBy { it.id }
        if (storedRuleIds.any { it !in byId }) return false
        val selected = storedRuleIds.mapNotNull { byId[it] }
        if (definitionFingerprint(rawRules, storedRuleIds.toSet()) != storedDefinitionFingerprint) return false
        val (packages, allowListMode) = policy(selected)
        return allowListMode == storedAllowListMode &&
            StreakRecoveryProtection.fingerprint(packages, allowListMode) == storedPolicyFingerprint
    }
}
