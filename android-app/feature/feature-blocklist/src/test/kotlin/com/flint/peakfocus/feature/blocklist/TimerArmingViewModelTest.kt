package com.flint.peakfocus.feature.blocklist

import androidx.datastore.core.DataStore
import androidx.datastore.preferences.core.Preferences
import androidx.datastore.preferences.core.emptyPreferences
import androidx.lifecycle.ViewModelStore
import com.flint.peakfocus.blocking.overlay.ProtectionStatus
import com.flint.peakfocus.core.datastore.*
import com.flint.peakfocus.core.history.StreakRecoveryProtection
import com.flint.peakfocus.core.model.*
import java.io.IOException
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.*
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.test.*
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test

@OptIn(ExperimentalCoroutinesApi::class)
class TimerArmingViewModelTest {
    private val dispatcher = StandardTestDispatcher()
    private val owners = mutableListOf<ViewModelStore>()
    private val base = 1_793_181_600_000L
    private var wallShift = 0L
    private fun clock() = AccessClockStamp(base + dispatcher.scheduler.currentTime + wallShift, 10_000 + dispatcher.scheduler.currentTime, "boot")
    private val app = InstalledApp("example.app", "Example", null)
    private var permissions = TimerPermissions(accessibilityEnabled = true)
    private var liveA = true
    private var applyFails = false
    private var requests = 0
    private var ids = 0
    private var permissionReads = 0
    private var recoveryProfile: StreakRecoveryProtection.BoundProfile? = null
    private val health = MutableStateFlow(readyTimerStatus(clock()))
    private class Disk : DataStore<Preferences> {
        private val values = MutableStateFlow(emptyPreferences())
        private val lock = Mutex()
        var fail = false
        var writes = 0
        override val data = values.asStateFlow()
        override suspend fun updateData(transform: suspend (Preferences) -> Preferences): Preferences = lock.withLock {
            val next = transform(values.value)
            if (fail) throw IOException("write failed")
            if (next != values.value) writes++
            values.value = next
            next
        }
    }
    private val disk = Disk()
    private val rules = DataStoreBlockRulesStore(disk)
    private val editor = DataStoreEditorCommitmentStore(disk, clockAtCommit = ::clock, defaultZone = { "UTC" })
    @Before fun main() { Dispatchers.setMain(dispatcher) }
    @After fun cleanup() { owners.forEach { it.clear() }; Dispatchers.resetMain() }
    private fun model(): TimerViewModel = TimerViewModel(rules, { listOf(app) }, editor, DataStoreHarderWaitStore(disk),
        now = { clock().wallEpochMs }, newId = { "attempt-${++ids}" }, ioDispatcher = dispatcher,
        protectionClock = ::clock, safety = { EditorSafety(true) }, protectionStatus = health,
        loadPermissions = { permissionReads++; permissions }, livePathA = { liveA }, requestEvaluation = {
            requests++
            if (applyFails) throw IOException("detector unavailable")
        }, recoveryProtection = { recoveryProfile }).also { vm -> owners += ViewModelStore().also { it.put("timer", vm) } }

    @Test fun `PC-61 no permissions declines before any Timer write and retains the draft`() = runTest(dispatcher) {
        permissions = TimerPermissions(); liveA = false
        val vm = model(); runCurrent(); vm.selectApps(listOf(app)); vm.selectDuration(5)
        val draft = vm.uiState.value.draft
        vm.start(); runCurrent()
        assertEquals(0, disk.writes); assertTrue(rules.rules.first().isEmpty())
        assertEquals(draft, vm.uiState.value.draft)
        assertFalse((vm.uiState.value.arming as TimerArmingState.Degraded).committed)
        assertEquals("Turn on Accessibility or grant Usage Access.", vm.uiState.value.error)
        assertTrue(vm.uiState.value.startErrorIsPrerequisite); assertEquals(0, requests)
    }

    @Test fun `PC-61 granted permission without a live service cannot save a Timer`() = runTest(dispatcher) {
        liveA = false
        val vm = model(); runCurrent(); vm.selectApps(listOf(app)); vm.start(); runCurrent()
        assertEquals(0, disk.writes); assertEquals(0, ids)
        assertTrue(vm.uiState.value.error!!.contains("service is not connected"))
    }

    @Test fun `PC-61 idle prerequisite check and retry never save or automatically repeat a refused start`() = runTest(dispatcher) {
        permissions = TimerPermissions(); liveA = false
        val vm = model()
        assertEquals("Checking protection…", vm.uiState.value.startPrerequisite)
        runCurrent(); vm.selectApps(listOf(app)); vm.selectDuration(5)
        val draft = vm.uiState.value.draft
        assertEquals("Turn on Accessibility or grant Usage Access.", vm.uiState.value.startPrerequisite)
        vm.start(); runCurrent()
        val reads = permissionReads
        vm.retryStartProtection(); runCurrent()
        assertEquals(reads + 1, permissionReads)
        assertEquals("Turn on Accessibility or grant Usage Access.", vm.uiState.value.startPrerequisite)
        assertEquals(0, disk.writes); assertEquals(0, ids)
        permissions = TimerPermissions(accessibilityEnabled = true); liveA = true
        health.value = readyTimerStatus(clock())
        vm.retryStartProtection(); runCurrent()
        assertNull(vm.uiState.value.startPrerequisite); assertNull(vm.uiState.value.error)
        assertEquals(draft, vm.uiState.value.draft)
        assertEquals(0, disk.writes); assertEquals(0, ids); assertTrue(rules.rules.first().isEmpty())
        vm.start(); runCurrent()
        assertEquals(1, ids); assertEquals(1, rules.rules.first().size)
    }

    @Test fun `PC-77 resume exposes lost detector before Begin without hiding the selection`() = runTest(dispatcher) {
        val vm = model(); runCurrent(); vm.selectApps(listOf(app)); vm.selectDuration(5)
        val draft = vm.uiState.value.draft
        assertNull(vm.uiState.value.startPrerequisite)
        advanceTimeBy(1_000); health.value = readyTimerStatus(clock()); runCurrent()
        vm.refreshHealth(force = false)
        assertNull("Periodic permission IO must not flash Checking over a current ready check", vm.uiState.value.startPrerequisite)
        runCurrent()
        liveA = false
        vm.refreshHealth(); runCurrent()
        assertEquals("Protection service is not connected. Retry or check setup.", vm.uiState.value.startPrerequisite)
        assertEquals(draft, vm.uiState.value.draft)
        assertEquals(0, disk.writes); assertEquals(0, ids)
    }

    @Test fun `PC-44 recovery committed after the screen check keeps the draft without a Timer write`() = runTest(dispatcher) {
        val start = clock()
        val committed = DataStoreProtectionTransactionStore(disk, ::clock) { "UTC" }.transact { snapshot ->
            val ledger = checkNotNull(snapshot.focus.protection)
            ProtectionMutation(snapshot.focus.copy(emergencyPass = snapshot.focus.emergencyPass.copy(usedAtEpochMs = start.wallEpochMs),
                protection = ledger.copy(cooldown = ProtectionCooldown("pass", start.wallEpochMs, start, 604_800_000),
                    recovery = ProtectionRecovery("pass", start, setOf("rule:work"), setOf("work"), emptySet(), 3_600_000),
                    operations = mapOf("pass" to ProtectionPassReceipt("pass", start, start, "scope")),
                    lastUsedAtEpochMs = start.wallEpochMs)), Unit)
        }
        assertTrue(committed is ProtectionCommit.Committed)
        // The deliberately older public status still looks ready; the serialized store must win.
        val vm = model(); runCurrent(); vm.selectApps(listOf(app)); vm.selectDuration(5)
        val draft = vm.uiState.value.draft; val writes = disk.writes
        vm.start(); runCurrent()
        assertEquals(writes, disk.writes); assertTrue(rules.rules.first().isEmpty())
        assertEquals(draft, vm.uiState.value.draft); assertEquals(0, requests)
        assertEquals("Protection recovery is active. Try again after recovery ends.", vm.uiState.value.error)
        assertFalse((vm.uiState.value.arming as TimerArmingState.Degraded).committed)
        val attemptedIds = ids
        vm.refreshHealth(); runCurrent()
        assertNotNull("The older public status cannot erase a serialized recovery refusal", vm.uiState.value.startPrerequisite)
        advanceTimeBy(3_600_001); health.value = readyTimerStatus(clock())
        vm.refreshHealth(); runCurrent()
        assertNull(vm.uiState.value.startPrerequisite); assertNull(vm.uiState.value.error)
        assertEquals(writes, disk.writes); assertEquals(draft, vm.uiState.value.draft)
        assertEquals(attemptedIds, ids); assertTrue(rules.rules.first().isEmpty())
    }

    @Test fun `PC-77 returning from permission settings clears the old refusal without Retry or auto-start`() = runTest(dispatcher) {
        permissions = TimerPermissions(); liveA = false
        val vm = model(); runCurrent(); vm.selectApps(listOf(app)); vm.selectDuration(5)
        val draft = vm.uiState.value.draft
        vm.start(); runCurrent()
        assertNotNull(vm.uiState.value.error); assertTrue(vm.uiState.value.startErrorIsPrerequisite)
        vm.refreshHealth(); runCurrent()
        assertEquals("Turn on Accessibility or grant Usage Access.", vm.uiState.value.error)
        permissions = TimerPermissions(accessibilityEnabled = true); liveA = true
        health.value = readyTimerStatus(clock())
        vm.refreshHealth(); runCurrent() // the same refresh used by ON_RESUME
        assertNull(vm.uiState.value.error); assertNull(vm.uiState.value.startPrerequisite)
        assertFalse(vm.uiState.value.startErrorIsPrerequisite)
        assertEquals(TimerArmingState.Idle, vm.uiState.value.arming)
        assertEquals(draft, vm.uiState.value.draft); assertTrue(vm.uiState.value.canStart)
        assertEquals(0, ids); assertEquals(0, disk.writes); assertEquals(0, requests)
    }

    @Test fun `PC-65 a healthy resume never hides an unsaved Timer storage failure`() = runTest(dispatcher) {
        val vm = model(); runCurrent(); vm.selectApps(listOf(app)); disk.fail = true
        vm.start(); runCurrent()
        val failure = vm.uiState.value.error
        assertNotNull(failure); assertFalse(vm.uiState.value.startErrorIsPrerequisite)
        val attempts = ids
        vm.refreshHealth(); runCurrent()
        assertEquals(failure, vm.uiState.value.error); assertNull(vm.uiState.value.startPrerequisite)
        assertEquals(attempts, ids); assertEquals(0, disk.writes); assertTrue(rules.rules.first().isEmpty())
    }

    @Test fun `PC-01 persisted success is Applying until a fresh exact-ID backend observation`() = runTest(dispatcher) {
        val vm = model(); runCurrent(); vm.selectApps(listOf(app)); vm.selectDuration(5); vm.start(); runCurrent()
        val saved = rules.rules.first().single()
        assertEquals(TimerArmingState.Applying(saved.id), vm.uiState.value.arming)
        assertEquals(1, requests)
        advanceTimeBy(1); health.value = readyTimerStatus(clock(), listOf("other")); runCurrent()
        assertTrue(vm.uiState.value.arming is TimerArmingState.Applying)
        health.value = readyTimerStatus(clock(), listOf(saved.id)); runCurrent()
        assertEquals(TimerArmingState.Armed(saved.id, clock()), vm.uiState.value.arming)
        assertEquals(listOf(saved), rules.rules.first())
    }

    @Test fun `P0-1 Path B with overlay saves and arms without Accessibility`() = runTest(dispatcher) {
        permissions = TimerPermissions(usageAccess = true, overlayGranted = true); liveA = false
        health.value = readyTimerStatus(clock()).copy(detectors = ProtectionStatus.DetectorHealth(false, ProtectionStatus.PathBState.ENFORCING, emptySet()))
        val vm = model(); runCurrent(); vm.selectApps(listOf(app)); vm.start(); runCurrent()
        val saved = rules.rules.first().single()
        health.value = readyTimerStatus(clock(), listOf(saved.id)).copy(detectors = health.value.detectors)
        runCurrent()
        assertTrue(vm.uiState.value.arming is TimerArmingState.Armed)
    }

    @Test fun `P0-1 Path B without overlay refuses the start before any Timer write`() = runTest(dispatcher) {
        permissions = TimerPermissions(usageAccess = true); liveA = false
        health.value = readyTimerStatus(clock()).copy(detectors = ProtectionStatus.DetectorHealth(false, ProtectionStatus.PathBState.ENFORCING, emptySet()))
        val vm = model(); runCurrent(); vm.selectApps(listOf(app)); vm.selectDuration(5)
        val draft = vm.uiState.value.draft
        vm.start(); runCurrent()
        assertEquals(0, disk.writes); assertTrue(rules.rules.first().isEmpty())
        assertEquals(draft, vm.uiState.value.draft)
        assertEquals("Flint can see app opens but cannot block yet. Allow Display over other apps, or turn on the Flint Accessibility service.", vm.uiState.value.error)
        assertTrue(vm.uiState.value.startErrorIsPrerequisite)
        assertFalse((vm.uiState.value.arming as TimerArmingState.Degraded).committed)
    }

    @Test fun `PC-65 storage failure leaves the draft and old rules while retry creates only one Timer`() = runTest(dispatcher) {
        val old = BlockRule("other", "Other", BlockTargets(apps = setOf(AppRef("other"))))
        rules.upsert(old)
        val vm = model(); runCurrent(); vm.selectApps(listOf(app)); disk.fail = true; vm.start(); runCurrent()
        assertEquals(listOf(old), rules.rules.first())
        assertFalse((vm.uiState.value.arming as TimerArmingState.Degraded).committed)
        assertEquals(setOf(AppRef(app.packageName, app.label)), vm.uiState.value.draft.apps)
        disk.fail = false; vm.start(); runCurrent()
        assertEquals(2, rules.rules.first().size); assertTrue(old in rules.rules.first())
        assertEquals(1, vm.uiState.value.sessions.size)
    }

    @Test fun `PC-65 committed apply failure reports recovery and retry uses the same ID and deadline`() = runTest(dispatcher) {
        applyFails = true
        val vm = model(); runCurrent(); vm.selectApps(listOf(app)); vm.selectDuration(5); vm.start(); runCurrent()
        val saved = rules.rules.first().single(); val writes = disk.writes
        assertTrue((vm.uiState.value.arming as TimerArmingState.Degraded).committed)
        advanceTimeBy(100); applyFails = false; health.value = readyTimerStatus(clock()); vm.retryArming(); runCurrent()
        assertEquals(1, ids); assertEquals(2, requests); assertEquals(writes, disk.writes)
        assertEquals(listOf(saved), rules.rules.first())
        assertTrue(vm.uiState.value.arming is TimerArmingState.Applying)
        health.value = readyTimerStatus(clock(), listOf(saved.id)); runCurrent()
        assertTrue(vm.uiState.value.arming is TimerArmingState.Armed)
    }

    @Test fun `PC-65 missing acknowledgement becomes degraded without erasing or extending the plan`() = runTest(dispatcher) {
        val vm = model(); runCurrent(); vm.selectApps(listOf(app)); vm.selectDuration(5); vm.start(); runCurrent()
        val saved = rules.rules.first().single()
        advanceTimeBy(TIMER_ARM_CONFIRMATION_MS); health.value = readyTimerStatus(clock()); runCurrent()
        assertTrue(vm.uiState.value.arming is TimerArmingState.Degraded)
        assertEquals(listOf(saved), rules.rules.first()); assertEquals(1, ids)
    }

    @Test fun `PC-77 lost permission degrades Armed and restored permission retries the same finite Timer`() = runTest(dispatcher) {
        val vm = model(); runCurrent(); vm.selectApps(listOf(app)); vm.selectDuration(5); vm.start(); runCurrent()
        val saved = rules.rules.first().single(); health.value = readyTimerStatus(clock(), listOf(saved.id)); runCurrent()
        assertTrue(vm.uiState.value.arming is TimerArmingState.Armed)
        permissions = TimerPermissions(); liveA = false; vm.refreshHealth(); runCurrent()
        assertTrue(vm.uiState.value.arming is TimerArmingState.Degraded)
        assertEquals(listOf(saved), rules.rules.first())
        permissions = TimerPermissions(accessibilityEnabled = true); liveA = true
        vm.retryArming(); runCurrent()
        assertTrue(vm.uiState.value.arming is TimerArmingState.Armed)
        assertEquals(listOf(saved), rules.rules.first()); assertEquals(1, ids)
    }

    @Test fun `PC-54 restored Timer stays visible across wall jumps using its stored elapsed anchor`() = runTest(dispatcher) {
        val rule = timerRule(TimerDraft(setOf(AppRef(app.packageName)), durationMinutes = 5), clock().wallEpochMs, "restored")
        assertTrue(editor.startTimer(rule, clock(), EditorSafety(true)))
        wallShift = 86_400_000
        val vm = model(); runCurrent()
        val displayed = vm.uiState.value.sessions.single()
        assertEquals(rule.id, displayed.id); assertEquals(300_000L, displayed.expiresAtEpochMs!! - clock().wallEpochMs)
        assertTrue(vm.uiState.value.arming is TimerArmingState.Applying)
        advanceTimeBy(TIMER_ARM_CONFIRMATION_MS); health.value = readyTimerStatus(clock()); runCurrent()
        assertTrue(vm.uiState.value.arming is TimerArmingState.Degraded)
        assertFalse(vm.uiState.value.canStart)
        assertEquals(listOf(rule), rules.rules.first())
    }

    @Test fun `P0-1 process restart never restores Armed without a fresh exact-ID observation`() = runTest(dispatcher) {
        // Force-stop relaunch: the status may still name an active cause, but with no
        // arm attempt in this process the timer must stay Idle, never Armed.
        health.value = readyTimerStatus(clock(), listOf("some-persisted-id"))
        val vm = model(); runCurrent()
        assertTrue(vm.uiState.value.sessions.isEmpty())
        assertEquals(TimerArmingState.Idle, vm.uiState.value.arming)
    }

    @Test fun `PC-77 Armed health lookups slow to ten seconds and an explicit resume refreshes immediately`() = runTest(dispatcher) {
        val vm = model(); runCurrent(); vm.selectApps(listOf(app)); vm.start(); runCurrent()
        val saved = rules.rules.first().single(); health.value = readyTimerStatus(clock(), listOf(saved.id)); runCurrent()
        vm.setVisible(true); runCurrent()
        val initial = permissionReads
        repeat(9) {
            advanceTimeBy(1_000); health.value = readyTimerStatus(clock(), listOf(saved.id)); runCurrent()
        }
        assertEquals(initial, permissionReads)
        advanceTimeBy(1_000); health.value = readyTimerStatus(clock(), listOf(saved.id)); runCurrent()
        assertEquals(initial + 1, permissionReads)
        vm.refreshHealth(); runCurrent(); assertEquals(initial + 2, permissionReads)
        vm.setVisible(false)
    }

    /**
     * A recovery offer shows only an app count; the Timer must commit the frozen selection so
     * the session actually shields those apps and earns credit. The per-session grant stays
     * the backstop if a caller bypasses this lock.
     */
    @Test fun `recovery Timer commits the frozen selection instead of the draft`() = runTest(dispatcher) {
        val today = java.time.LocalDate.of(2026, 12, 6)
        recoveryProfile = StreakRecoveryProtection.bind(
            packageNames = listOf("frozen.app"),
            allowListMode = true,
            recoveryDay = today,
            missedDay = today.minusDays(1),
            frozenAt = 0L,
        )!!
        val vm = model(); runCurrent(); vm.selectApps(listOf(app)); vm.selectDuration(5)
        vm.start(); runCurrent()

        val saved = rules.rules.first().single()
        assertEquals(setOf("frozen.app"), saved.targets.apps.map { it.packageName }.toSet())
        assertTrue("the frozen mode must be committed too", saved.targets.allowListMode)
    }
}
