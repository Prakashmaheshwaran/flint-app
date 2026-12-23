package com.flint.peakfocus.feature.stats

import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Button
import androidx.compose.material3.FilterChip
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalInspectionMode
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.flint.peakfocus.core.common.theme.FlintMotion
import com.flint.peakfocus.core.common.theme.FlintNumerals
import com.flint.peakfocus.core.common.theme.FlintPalette
import com.flint.peakfocus.core.common.theme.FlintSpacing
import com.flint.peakfocus.core.common.theme.FlintText
import com.flint.peakfocus.core.common.ui.FlintCard
import com.flint.peakfocus.core.common.ui.FlintSectionLabel
import com.flint.peakfocus.core.common.ui.FlintStreakCinematicStage
import com.flint.peakfocus.core.common.ui.FlintStreakEmber
import com.flint.peakfocus.core.common.ui.FocusStreakSheetCopy
import com.flint.peakfocus.core.common.ui.StreakCoolDeep
import com.flint.peakfocus.core.common.ui.StreakCoolTop
import com.flint.peakfocus.core.common.ui.StreakEmberMood
import com.flint.peakfocus.core.common.ui.StreakFlamePlacement
import com.flint.peakfocus.core.common.ui.rememberReducedMotion
import com.flint.peakfocus.core.history.FocusDay
import com.flint.peakfocus.core.history.FocusHistoryBridge
import com.flint.peakfocus.core.history.FocusHistoryText
import com.flint.peakfocus.core.history.FocusSummary
import com.flint.peakfocus.core.history.HistoryAvailability
import com.flint.peakfocus.core.history.StreakRecoveryPolicy
import com.flint.peakfocus.core.history.StreakRecoveryProtection
import java.time.format.DateTimeFormatter
import kotlinx.coroutines.launch

internal data class FocusPeriodTotals(val focused: String, val completed: Int, val endedEarly: Int)

internal fun focusPeriodTotals(days: List<FocusDay>): FocusPeriodTotals = FocusPeriodTotals(
    if (days.none { it.focusedMs != null }) "No data" else FocusHistoryText.duration(days.sumOf { it.focusedMs ?: 0 }),
    days.sumOf { it.completed }, days.sumOf { it.endedEarly },
)

/**
 * Single description for the Focus Streak hero group. Only what the group itself shows:
 * the streak and its motivation, read as two sentences. The card title is a heading above
 * the group, and the status/best lines below are their own nodes, so including them here
 * duplicated them.
 */
internal fun streakCardDescription(streakCaption: String, mood: StreakEmberMood, streak: Int): String =
    "$streakCaption. ${FocusStreakSheetCopy.motivation(mood, streak)}"

/** Independent of Usage Access: these are app-owned session events, never screen usage. */
@Composable
internal fun FocusSessionsSection() {
    if (LocalInspectionMode.current) {
        FlintSectionLabel("Focus sessions")
        return
    }
    val context = LocalContext.current
    val history by remember(context) { FocusHistoryBridge.summaries(context) }
        .collectAsStateWithLifecycle(initialValue = null)

    FocusStreakCard(history)
    StreakRecoveryCard(history)
    Spacer(Modifier.height(FlintSpacing.lg))
    FocusSessionsCard(history)
    Spacer(Modifier.height(FlintSpacing.cardGap))
    FlintSectionLabel("Screen usage")
    Spacer(Modifier.height(FlintSpacing.sm))
}

/**
 * The sessions card on its own. Taking the summary as a parameter keeps the Week/Day switch
 * testable without the live history bridge or the crash-prone emulator scroll path.
 */
@Composable
internal fun FocusSessionsCard(summary: FocusSummary?) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var retrying by remember { mutableStateOf(false) }
    var week by rememberSaveable { mutableStateOf(true) }
    var selectedDate by rememberSaveable { mutableStateOf<String?>(null) }
    FlintCard {
        FlintSectionLabel("Focus sessions")
        Text(
            FocusHistoryText.DEFINITION,
            style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier.padding(top = 8.dp),
        )
        if (summary == null || summary.availability == HistoryAvailability.UNAVAILABLE) {
            Text(FocusHistoryText.today(summary, context.resources), modifier = Modifier.padding(top = 12.dp))
            if (summary?.availability == HistoryAvailability.UNAVAILABLE) {
                Button(
                    enabled = !retrying,
                    onClick = {
                        retrying = true
                        scope.launch {
                            try {
                                FocusHistoryBridge.retry(context)
                            } finally {
                                // A failed retry must not leave the control stuck on "Retrying…".
                                retrying = false
                            }
                        }
                    },
                ) { Text(if (retrying) "Retrying…" else "Retry focus history") }
            }
        } else {
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                FilterChip(selected = !week, onClick = { week = false }, label = { Text("Day") })
                FilterChip(selected = week, onClick = { week = true }, label = { Text("Week") })
            }
            if (summary.availability == HistoryAvailability.EMPTY) {
                Text("No focus sessions yet", modifier = Modifier.padding(vertical = 8.dp))
            }
            val selected = summary.days.firstOrNull { it.date.toString() == selectedDate }
                ?: summary.days.lastOrNull()
            val shown = if (week) summary.days else listOfNotNull(selected)
            val totals = focusPeriodTotals(shown)
            Text(totals.focused, style = MaterialTheme.typography.headlineMedium, modifier = Modifier.testTag("focus.sessions.total"))
            Text(
                "${totals.completed} completed · ${totals.endedEarly} ended early",
                style = MaterialTheme.typography.bodyMedium,
            )
            Text(
                if (week) {
                    FocusHistoryText.weekLabel(summary.days)
                } else {
                    selected?.date?.format(DateTimeFormatter.ofPattern("EEE, MMM d")) ?: "Today"
                },
                style = MaterialTheme.typography.bodySmall,
                modifier = Modifier.padding(top = 4.dp),
            )
            Spacer(Modifier.height(16.dp))
            val maximum = maxOf(1L, summary.days.maxOfOrNull { it.focusedMs ?: 0 } ?: 0)
            Row(
                Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.Bottom,
            ) {
                summary.days.forEach { day ->
                    val label = day.date.format(DateTimeFormatter.ofPattern("EEEEE"))
                    val value = day.focusedMs?.let(FocusHistoryText::duration) ?: "No data"
                    Column(
                        Modifier
                            .weight(1f)
                            .selectable(
                                selected = day == selected && !week,
                                role = Role.Tab,
                                onClick = {
                                    selectedDate = day.date.toString()
                                    week = false
                                },
                            )
                            .semantics {
                                contentDescription =
                                    "${day.date}, $value focused, ${day.completed} completed, ${day.endedEarly} ended early"
                            },
                        horizontalAlignment = Alignment.CenterHorizontally,
                    ) {
                        Text(
                            if (day.focusedMs == null) "—" else value,
                            style = MaterialTheme.typography.labelSmall,
                            textAlign = TextAlign.Center,
                        )
                        Box(Modifier.height(72.dp), contentAlignment = Alignment.BottomCenter) {
                            day.focusedMs?.let { ms ->
                                Box(
                                    Modifier
                                        .width(16.dp)
                                        .height(if (ms == 0L) 2.dp else maxOf(3f, 68f * ms / maximum).dp)
                                        .background(
                                            MaterialTheme.colorScheme.primary,
                                            MaterialTheme.shapes.small,
                                        ),
                                )
                            }
                        }
                        Text(label, style = MaterialTheme.typography.labelSmall, modifier = Modifier.padding(top = 6.dp))
                    }
                }
            }
            FocusHistoryText.note(summary, shown, LocalContext.current.resources)?.let {
                Text(it, style = MaterialTheme.typography.bodySmall, modifier = Modifier.padding(top = 8.dp))
            }
        }
    }
}

@Composable
private fun StreakRecoveryCard(summary: FocusSummary?) {
    val context = LocalContext.current
    val snapshot by remember(context) { FocusHistoryBridge.store(context).snapshots }
        .collectAsStateWithLifecycle()
    var now by remember { mutableStateOf(System.currentTimeMillis()) }
    val zone = remember(now) { java.time.ZoneId.systemDefault() }
    val historyStart = remember(snapshot.historyStart, zone) {
        if (snapshot.historyStart <= 0L) null
        else java.time.Instant.ofEpochMilli(snapshot.historyStart).atZone(zone).toLocalDate()
    }
    androidx.compose.runtime.LaunchedEffect(Unit) {
        while (true) {
            now = System.currentTimeMillis()
            kotlinx.coroutines.delay(1_000)
        }
    }
    val eligibility = remember(summary, snapshot.events, now, zone, historyStart, snapshot.recoveryFloorAt) {
        if (summary == null || historyStart == null) null
        else StreakRecoveryPolicy.evaluate(
            summary.sessions, snapshot.events, now, zone, historyStart,
            // Degraded history cannot prove the allowance is unused: fail closed.
            readable = summary.availability == HistoryAvailability.VALUE,
            recoveryFloorAt = snapshot.recoveryFloorAt,
        )
    }
    val offer = eligibility as? StreakRecoveryPolicy.Eligibility.Offer
    val inspection = androidx.compose.ui.platform.LocalInspectionMode.current
    // Enforcement is a live fact from the real service instance, not the Settings string.
    val enforcementReady = remember(now) { FocusHistoryBridge.enforcementReady() }
    var protection by remember { mutableStateOf<StreakRecoveryProtection.BoundProfile?>(null) }
    // Durable binding is a side effect, never composition: it writes the challenge freeze to
    // disk and must not run while a frame is being built (or in a preview).
    androidx.compose.runtime.LaunchedEffect(
        offer?.challenge?.recoveryDay, inspection, enforcementReady,
    ) {
        val challenge = offer?.challenge
        protection = if (challenge == null || inspection) {
            null
        } else {
            // A bind can fail while enforcement is starting. Retry is bounded, and a challenge
            // change cancels the effect before a stale profile can be published.
            RecoveryBindRetry.run {
                val bound = FocusHistoryBridge.bindRecoveryProtectionOnIo(context, challenge)
                bound.profile ?: kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) {
                    FocusHistoryBridge.activeRecoveryProtection(context, challenge.recoveryDay)
                }
            }
        }
    }
    val enforcementIntact = remember(now, protection, enforcementReady) {
        enforcementReady && FocusHistoryBridge.recoveryGuard(context).isEnforcementIntact()
    }
    // Terminal for today: a process-generation change or a durable enforcement latch.
    // This is separate from Path A being unavailable right now.
    val challengeInterrupted = remember(now, protection) {
        if (protection == null) {
            false
        } else {
            FocusHistoryBridge.recoveryGuard(context).let {
                it.hasForeignWatchGeneration() || it.isLatchedBroken()
            }
        }
    }
    val ui = streakRecoveryUi(
        summary = summary,
        events = snapshot.events,
        now = now,
        zone = zone,
        historyStart = historyStart,
        protection = protection,
        enforcementIntact = enforcementIntact,
        recoveryFloorAt = snapshot.recoveryFloorAt,
        enforcementReady = enforcementReady,
        challengeInterrupted = challengeInterrupted,
    )
    val uiOffer = ui as? StreakRecoveryUi.Offer
    val recoveryState = remember { RecoveryCommitState() }
    val boundProtection = protection
    val recoveryAttempt = if (offer != null && uiOffer != null && boundProtection != null) {
        RecoveryAttempt(
            recoveryDay = offer.challenge.recoveryDay,
            requiredFocusedMs = offer.challenge.requiredFocusedMs,
            challengeId = boundProtection.challengeId,
            enforcementIntact = enforcementIntact,
            progressMinutes = uiOffer.progressMinutes,
            satisfied = uiOffer.satisfied,
        )
    } else {
        null
    }
    RecoveryCommitEffect(
        attempt = recoveryAttempt,
        state = recoveryState,
        commit = {
            when (val result = FocusHistoryBridge.tryCommitStreakRecovery(context, zone = zone)) {
                is com.flint.peakfocus.core.history.StreakRecoveryCommitter.Result.Success ->
                    RecoveryCommitOutcome.Success
                is com.flint.peakfocus.core.history.StreakRecoveryCommitter.Result.Rejected ->
                    RecoveryCommitOutcome.Rejected(
                        retryable = recoveryRejectionRetryable(result.reason),
                    )
                com.flint.peakfocus.core.history.StreakRecoveryCommitter.Result.PersistFailed ->
                    RecoveryCommitOutcome.PersistFailed
            }
        },
    )
    val showCelebration = recoveryState.celebration &&
        (recoveryAttempt == null || recoveryState.celebrationKey == recoveryAttempt.challengeKey)
    when (ui) {
        StreakRecoveryUi.Hidden -> Unit
        is StreakRecoveryUi.Unavailable -> FlintCard(modifier = Modifier.testTag("history.streak.recovery")) {
            FlintSectionLabel(StreakRecoveryCopy.TITLE, modifier = Modifier.semantics { heading() })
            Text(
                ui.message,
                style = MaterialTheme.typography.bodyMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
        is StreakRecoveryUi.Offer -> FlintCard(
            modifier = Modifier
                .testTag("history.streak.recovery")
                .semantics { contentDescription = ui.contentDescription },
        ) {
            FlintSectionLabel(StreakRecoveryCopy.TITLE, modifier = Modifier.semantics { heading() })
            Text(StreakRecoveryCopy.required(ui.requiredMinutes), style = MaterialTheme.typography.bodyMedium)
            Text(
                "Missed ${ui.missedDayLabel}",
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.padding(top = FlintSpacing.xs),
            )
            Text(
                ui.protectedAppsLabel,
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.padding(top = FlintSpacing.sm).testTag("history.streak.recovery.apps"),
            )
            if (ui.protectionLocked) {
                Text(
                    StreakRecoveryCopy.PROTECTION_LOCKED,
                    style = MaterialTheme.typography.bodySmall,
                    color = FlintPalette.Mist,
                    modifier = Modifier.padding(top = FlintSpacing.xs),
                )
            }
            Text(
                recoveryState.failure?.message ?: ui.statusLine,
                style = MaterialTheme.typography.labelLarge,
                color = FlintPalette.Ember,
                modifier = Modifier.padding(top = FlintSpacing.sm),
            )
            Text(
                ui.expiresLabel,
                style = MaterialTheme.typography.bodySmall,
                color = FlintPalette.Mist,
                modifier = Modifier.padding(top = FlintSpacing.xs),
            )
            Text(
                StreakRecoveryCopy.TOKEN_FREE,
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.padding(top = FlintSpacing.sm),
            )
            Text(
                StreakRecoveryCopy.FOOTNOTE,
                style = MaterialTheme.typography.bodySmall,
                color = FlintPalette.Mist,
                modifier = Modifier.padding(top = FlintSpacing.xs),
            )
        }
    }
    if (showCelebration) {
        Text(
            StreakRecoveryCopy.SUCCESS,
            style = MaterialTheme.typography.bodyMedium,
            color = FlintPalette.Ember,
            modifier = Modifier
                .testTag("history.streak.recovery.success")
                .padding(top = FlintSpacing.sm)
                .semantics { contentDescription = StreakRecoveryCopy.SUCCESS },
        )
    }
}

@Composable
private fun FocusStreakCard(summary: FocusSummary?) {
    when (val ui = focusStreakUi(summary)) {
        FocusStreakUi.Hidden -> Unit
        FocusStreakUi.Empty -> FlintCard(modifier = Modifier.testTag("history.streak")) {
            FlintSectionLabel(FocusStreakCopy.TITLE, modifier = Modifier.semantics { heading() })
            Text(
                FocusStreakCopy.EMPTY,
                style = MaterialTheme.typography.bodyMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
        is FocusStreakUi.Visible -> FocusStreakVisibleCard(ui)
    }
}

@Composable
private fun FocusStreakVisibleCard(ui: FocusStreakUi.Visible) {
    val reducedMotion = rememberReducedMotion()
    val numberColor = when (ui.emberMood) {
        StreakEmberMood.Active -> FlintPalette.Ember
        StreakEmberMood.Warning -> StreakCoolDeep
        StreakEmberMood.Dormant -> FlintPalette.Mist.copy(alpha = 0.72f)
    }
    // Hero number gradient: light top melting into the mood color.
    val numberBrush = when (ui.emberMood) {
        StreakEmberMood.Active -> Brush.verticalGradient(
            listOf(Color(0xFFFFE9B0), FlintPalette.Ember),
        )
        StreakEmberMood.Warning -> Brush.verticalGradient(
            listOf(StreakCoolTop, StreakCoolDeep),
        )
        StreakEmberMood.Dormant -> null
    }
    val statusColor = when (ui.emberMood) {
        StreakEmberMood.Active -> FlintPalette.Ember
        StreakEmberMood.Warning -> StreakCoolDeep
        StreakEmberMood.Dormant -> FlintPalette.Mist
    }
    // Bold sans hero number; Hanken Semibold is Flint's sans weight.
    val streakNumberStyle = TextStyle(
        fontFamily = FlintText,
        fontWeight = FontWeight.SemiBold,
        fontSize = 72.sp,
        lineHeight = 76.sp,
        letterSpacing = (-1.6).sp,
    ).merge(FlintNumerals)

    FlintCard(modifier = Modifier.testTag("history.streak")) {
        FlintSectionLabel(FocusStreakCopy.TITLE, modifier = Modifier.semantics { heading() })
        // Streak composition: flame → number → DAY STREAK → motivation.
        Box(
            modifier = Modifier
                .fillMaxWidth()
                .padding(top = FlintSpacing.sm)
                // Minimum, not fixed: the hero text grows with the system font scale, so a
                // hard 420dp box clipped the number/status at Large and accessibility sizes.
                .heightIn(min = 420.dp)
                .clip(RoundedCornerShape(32.dp))
                .semantics(mergeDescendants = true) {
                    // The card is announced once, as the streak itself. The title above is its
                    // own heading and status/best below are their own nodes, so repeating them
                    // here only produced duplicate announcements.
                    contentDescription = streakCardDescription(ui.streakCaption, ui.emberMood, ui.streak)
                },
            contentAlignment = Alignment.Center,
        ) {
            FlintStreakCinematicStage(
                mood = ui.emberMood,
                modifier = Modifier.matchParentSize(),
            )
            Column(
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.Center,
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 28.dp, vertical = 28.dp)
                    // Visual-only: the description above covers number, label and motivation,
                    // so the decorative flame and the split text can never be re-announced.
                    .clearAndSetSemantics { },
            ) {
                FlintStreakEmber(
                    mood = ui.emberMood,
                    size = StreakFlamePlacement.Insights,
                )
                AnimatedContent(
                    targetState = ui.streak,
                    transitionSpec = {
                        val enter = if (reducedMotion) {
                            fadeIn(tween(FlintMotion.DurationShort))
                        } else if (targetState > initialState) {
                            slideInVertically(tween(FlintMotion.DurationMedium)) { it / 5 } +
                                fadeIn(tween(FlintMotion.DurationMedium))
                        } else {
                            slideInVertically(tween(FlintMotion.DurationMedium)) { -it / 5 } +
                                fadeIn(tween(FlintMotion.DurationMedium))
                        }
                        val exit = if (reducedMotion) {
                            fadeOut(tween(FlintMotion.DurationShort))
                        } else if (targetState > initialState) {
                            slideOutVertically(tween(FlintMotion.DurationMedium)) { -it / 5 } +
                                fadeOut(tween(FlintMotion.DurationShort))
                        } else {
                            slideOutVertically(tween(FlintMotion.DurationMedium)) { it / 5 } +
                                fadeOut(tween(FlintMotion.DurationShort))
                        }
                        enter togetherWith exit
                    },
                    label = "streak-number",
                ) { value ->
                    Text(
                        value.toString(),
                        style = if (numberBrush == null) {
                            streakNumberStyle
                        } else {
                            streakNumberStyle.copy(brush = numberBrush)
                        },
                        color = if (numberBrush == null) numberColor else Color.Unspecified,
                        textAlign = TextAlign.Center,
                        modifier = Modifier.padding(top = 10.dp),
                    )
                }
                Text(
                    FocusStreakSheetCopy.DAY_STREAK.uppercase(),
                    style = MaterialTheme.typography.labelMedium,
                    color = numberColor.copy(alpha = 0.95f),
                    textAlign = TextAlign.Center,
                    modifier = Modifier.padding(top = 8.dp),
                )
                Text(
                    FocusStreakSheetCopy.motivation(ui.emberMood, ui.streak),
                    style = MaterialTheme.typography.bodySmall,
                    color = FlintPalette.Mist.copy(alpha = 0.78f),
                    textAlign = TextAlign.Center,
                    modifier = Modifier.padding(top = 14.dp, start = 12.dp, end = 12.dp),
                )
            }
        }

        ui.statusLine?.let { line ->
            Text(
                line,
                style = MaterialTheme.typography.labelLarge,
                color = statusColor,
                textAlign = TextAlign.Center,
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(top = FlintSpacing.md),
            )
        }
        ui.bestCaption?.let { best ->
            Text(
                best,
                style = MaterialTheme.typography.bodySmall,
                color = FlintPalette.Mist,
                textAlign = TextAlign.Center,
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(top = FlintSpacing.sm)
                    .semantics { contentDescription = best },
            )
        }

        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(top = FlintSpacing.md)
                .semantics { contentDescription = FocusStreakCopy.WEEK_STRIP },
            horizontalArrangement = Arrangement.Center,
        ) {
            ui.days.forEach { day ->
                Box(
                    modifier = Modifier
                        .padding(horizontal = 5.dp)
                        .size(if (day.isToday) 9.dp else 7.dp)
                        .background(
                            color = when {
                                day.kind == FocusStreakDayKind.COMPLETED || day.kind == FocusStreakDayKind.RECOVERED ->
                                    FlintPalette.Ember.copy(alpha = if (day.isToday) 0.95f else 0.7f)
                                day.isToday -> FlintPalette.Mist.copy(alpha = 0.55f)
                                else -> MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.55f)
                            },
                            shape = CircleShape,
                        )
                        .semantics { contentDescription = day.contentDescription },
                )
            }
        }
        Text(
            ui.weekCaption,
            style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            textAlign = TextAlign.Center,
            modifier = Modifier
                .fillMaxWidth()
                .padding(top = FlintSpacing.xs),
        )
        Text(
            ui.footnote,
            style = MaterialTheme.typography.bodySmall,
            color = FlintPalette.Mist,
            textAlign = TextAlign.Center,
            modifier = Modifier
                .fillMaxWidth()
                .padding(top = FlintSpacing.sm),
        )
    }
}
