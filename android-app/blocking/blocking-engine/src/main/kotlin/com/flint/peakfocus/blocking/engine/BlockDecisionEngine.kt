package com.flint.peakfocus.blocking.engine

import com.flint.peakfocus.core.model.BlockRule
import com.flint.peakfocus.core.model.SafetyFloor
import com.flint.peakfocus.core.model.Schedule
import com.flint.peakfocus.core.model.Verdict
import java.time.ZoneId

/**
 * The pure decision core of Flint's blocker.
 *
 * Given the current foreground context (package + optional browser URL) and the set of rules
 * that are currently active, it returns a [Verdict]. It has **no Android dependencies**: the
 * AccessibilityService path and the UsageStatsManager poll path both call [decide], so the
 * verdict is identical regardless of which detector fired. This is what keeps enforcement
 * consistent as the app degrades from path A to path B.
 */
class BlockDecisionEngine {

    /**
     * @param foregroundPackage package currently in the foreground.
     * @param foregroundUrl browser URL if known (AccessibilityService node read), else null.
     * @param activeRules rules whose schedule is currently active (or manual Block Now sessions).
     * @param selfPackage Flint's own package — we never block ourselves (escape hatch lives in app).
     * @param nowEpochMs wall-clock instant for one-shot session expiry ([BlockRule.expiresAtEpochMs]);
     *   negative = "no clock supplied" → expiry not checked (same sentinel style as the others).
     */
    fun decide(
        foregroundPackage: String,
        foregroundUrl: String?,
        activeRules: List<BlockRule>,
        selfPackage: String,
        nowMinutesOfDay: Int = -1,
        weekday: Int = -1,
        nowEpochMs: Long = -1L,
    ): Verdict {
        // Static safety floor first (blank, Flint, system UI, Settings/permission recovery,
        // telephony/emergency): no rule — block list, allow list, schedule or Sleep — reaches
        // these. Runtime surfaces (custom default dialer/launcher) are added by the detectors.
        if (SafetyFloor.isProtected(foregroundPackage, selfPackage)) return Verdict.Allow

        // Canonicalize once: this runs on every foreground change, against every domain of
        // every active rule, and the address bar does not change between those comparisons.
        val foregroundHost = foregroundUrl?.let(HostCanonicalizer::canonicalize)

        // Strictest match wins, not first match: overlapping rules are normal (the legacy
        // quick blocklist projects the same targets a Block Now session freezes), and taking
        // the first would let an EASY rule shadow a HARDCORE session — its free break would
        // then stand down *all* enforcement for the exemption window. At equal tier, the
        // latest end wins; an ongoing/unknown end must not promise a finite unblock time.
        var strictest: BlockRule? = null
        var strictestReason = ""
        for (rule in activeRules) {
            if (!isEnforcing(rule, nowEpochMs, ZoneId.systemDefault(), nowMinutesOfDay, weekday)) continue
            val targets = rule.targets

            val reason = when {
                targets.allowListMode ->
                    if (targets.apps.none { it.packageName == foregroundPackage }) {
                        "allow-list mode: $foregroundPackage is not allowed"
                    } else {
                        null
                    }
                targets.apps.any { it.packageName == foregroundPackage } ->
                    "blocked app: $foregroundPackage"
                foregroundHost != null && targets.domains.any { hostMatches(foregroundHost, it.domain) } ->
                    "blocked website: $foregroundUrl"
                else -> null
            } ?: continue

            if (stricterThan(rule, strictest, nowEpochMs, nowMinutesOfDay)) {
                strictest = rule
                strictestReason = reason
            }
        }
        return strictest?.let { Verdict.Block(it.id, strictestReason) } ?: Verdict.Allow
    }

    /**
     * Per-rule enforcement gate used by [decide]: a live runtime evaluation wins when present,
     * otherwise schedule and expiry. Callers holding the same projected rule list as the engine
     * get exactly the engine's answer, including Pomodoro rests, `stopAtOccurrenceEnd` and the
     * saved occurrence zone.
     */
    fun isEnforcing(
        rule: BlockRule,
        nowEpochMs: Long,
        zone: ZoneId,
        nowMinutesOfDay: Int,
        weekday: Int,
    ): Boolean {
        if (!rule.enabled) return false
        val occurrence = rule.runtime?.evaluation
        if (occurrence != null) return occurrence.active
        return scheduleEnforcesAt(rule, nowEpochMs, zone, nowMinutesOfDay, weekday)
    }

    /**
     * Whether [rule]'s schedule and expiry enforce at one instant, using the same semantics as
     * [decide]: expiry, dated one-time windows through [ScheduleOccurrences], weekly windows
     * through [scheduleActive]. Runtime occurrence evaluation is deliberately not consulted -
     * callers evaluate a *stored* instant (a recovery freeze), so the answer must depend only
     * on the rule definition and that instant.
     */
    fun isEnforcingAt(rule: BlockRule, atMs: Long, zone: ZoneId = ZoneId.systemDefault()): Boolean {
        if (!rule.enabled || atMs < 0) return false
        val local = java.time.Instant.ofEpochMilli(atMs).atZone(zone)
        return scheduleEnforcesAt(
            rule, atMs, zone, local.hour * 60 + local.minute, local.dayOfWeek.value,
        )
    }

    /** Shared schedule/expiry gate for [decide] and [isEnforcingAt]. */
    private fun scheduleEnforcesAt(
        rule: BlockRule,
        nowEpochMs: Long,
        zone: ZoneId,
        nowMinutesOfDay: Int,
        weekday: Int,
    ): Boolean {
        if (rule.isExpired(nowEpochMs)) return false
        val schedule = rule.schedule ?: return true
        // A dated one-time window is evaluated at its instant: minutes-of-day and weekday
        // cannot describe it, and reading it as a weekly pattern would make it repeat.
        // An unknown clock cannot prove it inactive, so it is skipped fail-closed there.
        if (schedule.date != null) {
            return nowEpochMs >= 0 && ScheduleOccurrences.containing(schedule, zone, nowEpochMs) != null
        }
        return scheduleActive(schedule, nowMinutesOfDay, weekday)
    }

    /** Higher tier, then latest/unknown end, then stable rule ID; input order is irrelevant. */
    private fun stricterThan(candidate: BlockRule, incumbent: BlockRule?, nowEpochMs: Long, nowMinutesOfDay: Int): Boolean {
        incumbent ?: return true
        if (candidate.breakLevel != incumbent.breakLevel) {
            return candidate.breakLevel.ordinal > incumbent.breakLevel.ordinal
        }
        val candidateEnd = ruleWindowEnd(candidate, nowEpochMs, nowMinutesOfDay)
        val incumbentEnd = ruleWindowEnd(incumbent, nowEpochMs, nowMinutesOfDay)
        if (candidateEnd != incumbentEnd) {
            return candidateEnd == null || (incumbentEnd != null && candidateEnd > incumbentEnd)
        }
        return candidate.id < incumbent.id
    }

    /** True if [url]'s host equals [domain] or is a subdomain of it. */
    internal fun domainMatches(url: String, domain: String): Boolean {
        val host = extractHost(url) ?: return false
        return hostMatches(host, domain)
    }

    /**
     * Equality-or-subdomain, with [host] already canonical.
     *
     * [domain] is canonicalized on each call rather than at save time because rules reach us
     * from DataStore and from older builds that never ran the website field's `normalizeDomain`
     * — a rule stored as `WWW.Reddit.com` still has to shield Reddit.
     */
    private fun hostMatches(host: String, domain: String): Boolean {
        val d = HostCanonicalizer.canonicalize(domain) ?: return false
        return host == d || host.endsWith(".$d")
    }

    /** Host of a browser address bar, in the same shape rule domains are stored in. */
    fun extractHost(url: String): String? = HostCanonicalizer.canonicalize(url)

    /**
     * Whether a rule's schedule is active now. A null schedule = always active. A negative
     * [nowMinutesOfDay] means "no time supplied" → treat as active (the always-on blocklist case).
     * Handles overnight windows (start > end, e.g. 22:00–06:00): the pre-midnight head belongs
     * to the current day, but the post-midnight tail is the *previous* day's window spilling
     * over — so its day-of-week gate tests the previous ISO day ("Mon 22:00–06:00, Mondays"
     * blocks Tue 00:30, not Mon 00:30). [weekday] uses ISO numbering (1=Mon…7=Sun) — the same
     * contract as `Schedule.daysOfWeek` in core-model; callers holding a `Calendar.DAY_OF_WEEK`
     * (1=Sun…7=Sat) must convert via [IsoWeekday.fromCalendar]. Empty daysOfWeek = every day.
     *
     * A **dated** one-time window is never active here: its single occurrence is defined by an
     * instant, not by a repeating minute range, and returning `true` for a matching clock time
     * would make it repeat weekly. Callers that hold the current instant must evaluate it with
     * [ScheduleOccurrences.containing] in the rule's saved zone (as [decide] does).
     */
    internal fun scheduleActive(schedule: Schedule?, nowMinutesOfDay: Int, weekday: Int): Boolean {
        schedule ?: return true
        if (schedule.date != null) return false
        if (nowMinutesOfDay < 0) return true
        val start = schedule.startMinuteOfDay
        val end = schedule.endMinuteOfDay
        if (start <= end) {
            return dayAllowed(schedule, weekday) && nowMinutesOfDay in start until end
        }
        return when { // overnight
            nowMinutesOfDay >= start -> dayAllowed(schedule, weekday) // head: today's window
            nowMinutesOfDay < end -> dayAllowed(schedule, previousWeekday(weekday)) // tail: yesterday's
            else -> false
        }
    }

    /** Day-of-week gate: empty [Schedule.daysOfWeek] = every day; [weekday] <= 0 = unknown → don't gate. */
    private fun dayAllowed(schedule: Schedule, weekday: Int): Boolean =
        schedule.daysOfWeek.isEmpty() || weekday <= 0 || weekday in schedule.daysOfWeek

    /** Previous ISO day, preserving the "unknown" sentinel (<= 0) unchanged. */
    private fun previousWeekday(weekday: Int): Int =
        if (weekday <= 0) weekday else DayMath.previousIsoDay(weekday)
}
