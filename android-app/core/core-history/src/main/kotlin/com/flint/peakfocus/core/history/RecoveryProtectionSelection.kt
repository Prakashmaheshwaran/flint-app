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
     * Permanent rules whose *definition* enforces at [atMillis] (schedule and expiry only, no
     * live runtime state). This is reproducible from durable storage at any later time, so it
     * can represent the complete permanent configuration as it stood at the freeze instant.
     */
    fun definitionActiveIds(
        durableRules: List<BlockRule>,
        atMillis: Long,
        zone: ZoneId = ZoneId.systemDefault(),
        /**
         * Saved occurrence zone per rule. The engine evaluates a configured rule's schedule in
         * its saved zone ([RuleRuntime.zoneId]); only rules without runtime state fall back to
         * the device zone. Callers pass the durable editor zone map.
         */
        zoneForRule: (BlockRule) -> ZoneId = { zone },
    ): Set<String> {
        val engine = BlockDecisionEngine()
        return durableRules.asSequence()
            .filter { !it.id.startsWith(BlockRule.SESSION_ID_PREFIX) }
            .filter { it.enabled && engine.isEnforcingAt(it, atMillis, zoneForRule(it)) }
            .mapTo(linkedSetOf()) { it.id }
    }

    /**
     * Digest of the complete permanent configuration eligible at [atMillis]: every rule that
     * would enforce then, with all its durable enforcement fields. Adding, deleting or editing
     * such a rule changes it; an inactive rule or a later schedule boundary does not.
     */
    fun completeDefinitionFingerprint(
        durableRules: List<BlockRule>,
        atMillis: Long,
        zone: ZoneId = ZoneId.systemDefault(),
        zoneForRule: (BlockRule) -> ZoneId = { zone },
    ): String {
        val ids = definitionActiveIds(durableRules, atMillis, zone, zoneForRule)
        return StreakRecoveryProtection.definitionFingerprint(durableRules.filter { it.id in ids })
    }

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
        durableRules: List<BlockRule>,
        atMillis: Long,
        zone: ZoneId = ZoneId.systemDefault(),
        zoneForRule: (BlockRule) -> ZoneId = { zone },
    ): Boolean {
        if (storedRuleIds.isEmpty() || storedDefinitionFingerprint.isEmpty()) return false
        // The complete configuration eligible at the original instant, not today's set.
        if (completeDefinitionFingerprint(durableRules, atMillis, zone, zoneForRule) != storedDefinitionFingerprint) {
            return false
        }
        val byId = durableRules.associateBy { it.id }
        if (storedRuleIds.any { it !in byId }) return false
        val (packages, allowListMode) = policy(storedRuleIds.mapNotNull { byId[it] })
        return allowListMode == storedAllowListMode &&
            StreakRecoveryProtection.fingerprint(packages, allowListMode) == storedPolicyFingerprint
    }
}
