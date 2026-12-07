package com.flint.peakfocus.core.history

import com.flint.peakfocus.core.model.BlockRule
import java.security.MessageDigest
import java.time.LocalDate

/**
 * Architecture (protected streak recovery):
 *
 * Decision: freeze the user's **established** protection targets at recovery-offer bind time,
 * reuse the existing timer/session blocking engine for the challenge duration (no second
 * arbitrary penalty), and credit only sessions whose opaque target fingerprint matches the
 * freeze. Do not infer distraction from app category or usage surveillance.
 *
 * Why not "extend the last pre-miss session profile"? Focus history does not retain package
 * lists, so a pre-miss snapshot is unavailable without a new always-on selection log. The
 * smallest defensible change is freezing the current enabled permanent block-rule targets
 * (the established protection configuration) when the offer binds.
 *
 * Rolling 30-day token: [StreakRecoveryPolicy.COOLDOWN_MS] wall-clock milliseconds after the
 * last well-formed `streak_recovered.at` (timezone-independent duration; DST does not stretch
 * or shrink the cooldown).
 */
object StreakRecoveryProtection {
    /** v2: SHA-256 digest so history `started.grant` never embeds raw package names. */
    const val FINGERPRINT_VERSION = "v2"

    /** Version of the canonical definition digest; bump when a field is added. */
    const val DEFINITION_VERSION = "def-v1"

    data class BoundProfile(
        val fingerprint: String,
        val packageNames: List<String>,
        val allowListMode: Boolean,
        val recoveryDay: LocalDate,
        val missedDay: LocalDate,
        val frozenAt: Long,
        /** Identity of this challenge; a latch is scoped to it, not to the device date. */
        val challengeId: String = "",
        /**
         * Canonical digest of the permanent rule definitions that were enforcing at
         * [frozenAt]. The package fingerprint above covers only the effective selection, so
         * an expiry, schedule or identity edit that leaves that selection unchanged would
         * otherwise go unnoticed. Empty on legacy profiles (unverifiable, fails closed at
         * commit).
         */
        val definitionFingerprint: String = "",
        /** Stable ids of the rules that enforced when the challenge was frozen. */
        val definitionRuleIds: List<String> = emptyList(),
    ) {
        val isEmpty: Boolean get() = packageNames.isEmpty()
    }

    /** One normalization for both digests: trim, drop blanks, deduplicate, sort. */
    fun normalizePackages(packageNames: Collection<String>): List<String> = packageNames.asSequence()
        .map { it.trim() }
        .filter { it.isNotEmpty() }
        .distinct()
        .sorted()
        .toList()

    /**
     * Opaque, order-independent fingerprint. Raw packages stay only in the guard sidecar;
     * history stores this digest in `started.grant`.
     */
    fun fingerprint(packageNames: Collection<String>, allowListMode: Boolean): String {
        val normalized = normalizePackages(packageNames)
        val mode = if (allowListMode) "a" else "b"
        val material = "$FINGERPRINT_VERSION|$mode|${normalized.joinToString("\u0001")}"
        val digest = MessageDigest.getInstance("SHA-256").digest(material.toByteArray(Charsets.UTF_8))
        return digest.joinToString("") { byte -> "%02x".format(byte) }
    }

    /**
     * Canonical digest of the enforcement-relevant fields of [rules]. Rules must already be
     * filtered to those enforcing at the freeze instant and are ordered by stable identity, so
     * input order is irrelevant. Deliberately excluded: display name, labels and volatile
     * runtime evaluation/editor anchors.
     */
    fun definitionFingerprint(rules: List<BlockRule>): String {
        val canonical = rules.sortedBy { it.id }.joinToString("\n") { rule ->
            val schedule = rule.schedule?.let { schedule ->
                listOf(
                    schedule.startMinuteOfDay,
                    schedule.endMinuteOfDay,
                    schedule.date ?: "*",
                    schedule.daysOfWeek.sorted().joinToString(","),
                ).joinToString(":")
            } ?: "-"
            val pomodoro = rule.pomodoro?.let {
                "${it.focusMinutes}/${it.restMinutes}/${it.rounds}/${it.longRestMinutes ?: "-"}/${it.longRestEvery ?: "-"}"
            } ?: "-"
            listOf(
                DEFINITION_VERSION,
                rule.id,
                rule.enabled,
                rule.targets.allowListMode,
                normalizePackages(rule.targets.apps.map { it.packageName }).joinToString(","),
                rule.targets.domains.map { it.domain }.distinct().sorted().joinToString(","),
                schedule,
                rule.expiresAtEpochMs ?: "-",
                rule.breakLevel.name,
                pomodoro,
            ).joinToString("|")
        }
        val digest = MessageDigest.getInstance("SHA-256").digest(canonical.toByteArray(Charsets.UTF_8))
        return digest.joinToString("") { byte -> "%02x".format(byte) }
    }

    /**
     * Whether a stored definition digest is usable proof for the current one. A legacy/empty
     * stored value is unverifiable and must never match.
     */
    fun definitionMatches(stored: String, current: String, selectionReady: Boolean = true): Boolean =
        selectionReady && stored.isNotEmpty() && stored == current

    fun bind(
        packageNames: Collection<String>,
        allowListMode: Boolean,
        recoveryDay: LocalDate,
        missedDay: LocalDate,
        frozenAt: Long,
        challengeId: String = java.util.UUID.randomUUID().toString(),
        definitionFingerprint: String = "",
        definitionRuleIds: List<String> = emptyList(),
    ): BoundProfile? {
        val normalized = packageNames.asSequence()
            .map { it.trim() }
            .filter { it.isNotEmpty() }
            .distinct()
            .sorted()
            .toList()
        if (normalized.isEmpty()) return null
        return BoundProfile(
            fingerprint = fingerprint(normalized, allowListMode),
            packageNames = normalized,
            allowListMode = allowListMode,
            recoveryDay = recoveryDay,
            missedDay = missedDay,
            frozenAt = frozenAt,
            challengeId = challengeId,
            definitionFingerprint = definitionFingerprint,
            definitionRuleIds = definitionRuleIds,
        )
    }

    fun matches(
        packageNames: Collection<String>,
        allowListMode: Boolean,
        expectedFingerprint: String,
    ): Boolean = fingerprint(packageNames, allowListMode) == expectedFingerprint

    /** Session IDs whose `started` event carries the frozen protection fingerprint in `grant`. */
    fun qualifyingSessionIds(events: List<HistoryEvent>, fingerprint: String): Set<String> {
        if (fingerprint.isBlank()) return emptySet()
        return events.asSequence()
            .filter {
                it.knownType == HistoryEventType.STARTED &&
                    it.grant == fingerprint &&
                    it.session.isNotBlank()
            }
            .map { it.session }
            .toSet()
    }

    fun focusedMsOnDay(
        sessions: List<FocusSession>,
        day: java.time.LocalDate,
        zone: java.time.ZoneId,
        events: List<HistoryEvent>,
        fingerprint: String,
    ): Long {
        val qualified = qualifyingSessionIds(events, fingerprint)
        if (qualified.isEmpty()) return 0L
        return sessions.asSequence()
            .filter {
                it.outcome == SessionOutcome.COMPLETED &&
                    it.id in qualified &&
                    StreakRecoveryPolicy.recordedDay(it, zone) == day
            }
            .sumOf { it.focusedMs.coerceAtLeast(0L) }
    }
}
