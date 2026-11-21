package com.flint.peakfocus.core.nfc

import com.flint.peakfocus.core.model.AppGroup
import com.flint.peakfocus.core.model.AppRef
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.async
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test

class NfcTriggerCoordinatorTest {

    private val token = ByteArray(16) { (it + 1).toByte() }
    private val tokenHex = NfcPayload.hex(token)
    private val otherToken = ByteArray(16) { (it + 101).toByte() }

    private fun registration(
        targetId: String = "group-1",
        enabled: Boolean = true,
        alias: String = "Bedroom Sleep",
    ) = NfcTagRegistration(
        tokenHex = tokenHex,
        alias = alias,
        targetKind = NfcTargetKind.APP_GROUP,
        targetId = targetId,
        durationMinutes = 30,
        breakLevel = NfcBreakLevel.EASY,
        enabled = enabled,
        createdAtMs = 1_700_000_000_000L,
    )

    private fun group(id: String = "group-1", apps: Set<AppRef> = setOf(AppRef("com.example.app"))) =
        AppGroup(id = id, name = "G $id", apps = apps)

    private class RecordingPort(var result: NfcStartResult = NfcStartResult.Started) : NfcSessionStartPort {
        val calls = mutableListOf<Pair<String, String>>()
        override suspend fun start(group: AppGroup, registration: NfcTagRegistration): NfcStartResult {
            calls += group.id to registration.alias
            return result
        }
    }

    private fun coordinator(
        registry: NfcTagRegistry,
        groups: List<AppGroup>,
        port: RecordingPort,
        now: () -> Long = { 0L },
        debounceMs: Long = 2_000L,
    ) = NfcTriggerCoordinator(registry, { groups }, port, debounceMs, now)

    // 1. valid registered tag
    @Test
    fun `a valid registered tag starts exactly one session`() = runBlocking {
        val port = RecordingPort()
        val coordinator = coordinator(InMemoryNfcTagRegistry(listOf(registration())), listOf(group()), port)

        val outcome = coordinator.onTagPayload(NfcPayload.encode(token))

        assertTrue(outcome is NfcTriggerOutcome.Started)
        assertEquals("Bedroom Sleep", (outcome as NfcTriggerOutcome.Started).alias)
        assertEquals(listOf("group-1" to "Bedroom Sleep"), port.calls)
    }

    // 2. unknown token
    @Test
    fun `an unknown token never reaches the session port`() = runBlocking {
        val port = RecordingPort()
        val coordinator = coordinator(InMemoryNfcTagRegistry(emptyList()), listOf(group()), port)

        assertEquals(NfcTriggerOutcome.NoOpUnknown, coordinator.onTagPayload(NfcPayload.encode(token)))
        assertTrue(port.calls.isEmpty())
    }

    // 3. disabled registration
    @Test
    fun `a disabled registration never starts`() = runBlocking {
        val port = RecordingPort()
        val coordinator = coordinator(
            InMemoryNfcTagRegistry(listOf(registration(enabled = false))), listOf(group()), port,
        )

        assertEquals(NfcTriggerOutcome.NoOpDisabled, coordinator.onTagPayload(NfcPayload.encode(token)))
        assertTrue(port.calls.isEmpty())
    }

    // 4. deleted target
    @Test
    fun `a deleted target reports deleted and never starts`() = runBlocking {
        val port = RecordingPort()
        val coordinator = coordinator(
            InMemoryNfcTagRegistry(listOf(registration(targetId = "gone"))), listOf(group()), port,
        )

        assertEquals(NfcTriggerOutcome.NoOpDeletedTarget, coordinator.onTagPayload(NfcPayload.encode(token)))
        assertTrue(port.calls.isEmpty())
    }

    // 5. ambiguous target
    @Test
    fun `duplicate target ids report ambiguous and never fall through to the first match`() = runBlocking {
        val port = RecordingPort()
        val duplicates = listOf(group("group-1"), group("group-1"))
        val coordinator = coordinator(InMemoryNfcTagRegistry(listOf(registration())), duplicates, port)

        assertEquals(NfcTriggerOutcome.NoOpAmbiguousTarget, coordinator.onTagPayload(NfcPayload.encode(token)))
        assertTrue("ambiguity must never start a session", port.calls.isEmpty())
    }

    // 6. empty target selection
    @Test
    fun `an empty selection is refused`() = runBlocking {
        val port = RecordingPort()
        val coordinator = coordinator(
            InMemoryNfcTagRegistry(listOf(registration())),
            listOf(group(apps = emptySet())),
            port,
        )

        assertEquals(NfcTriggerOutcome.RefusedEmptySelection, coordinator.onTagPayload(NfcPayload.encode(token)))
        assertTrue(port.calls.isEmpty())
    }

    // 7. malformed payload
    @Test
    fun `a malformed payload never reaches the registry or the port`() = runBlocking {
        val port = RecordingPort()
        val coordinator = coordinator(InMemoryNfcTagRegistry(listOf(registration())), listOf(group()), port)

        assertEquals(NfcTriggerOutcome.RefusedMalformed, coordinator.onTagPayload(ByteArray(4)))
        assertEquals(NfcTriggerOutcome.RefusedMalformed, coordinator.onTagPayload(null))
        assertTrue(port.calls.isEmpty())
    }

    // 8. duplicate taps
    @Test
    fun `repeated taps inside the window execute once`() = runBlocking {
        val port = RecordingPort()
        var now = 0L
        val coordinator = coordinator(
            InMemoryNfcTagRegistry(listOf(registration())), listOf(group()), port, now = { now },
        )

        val first = coordinator.onTagPayload(NfcPayload.encode(token))
        now = 1_999L
        val second = coordinator.onTagPayload(NfcPayload.encode(token))
        now = 2_000L
        val third = coordinator.onTagPayload(NfcPayload.encode(token))

        assertTrue(first is NfcTriggerOutcome.Started)
        assertEquals(NfcTriggerOutcome.RefusedDuplicateTap, second)
        assertTrue(third is NfcTriggerOutcome.Started)
        assertEquals("one execution per window", 2, port.calls.size)
    }

    // 9. two-tag race: the engine refuses the second
    @Test
    fun `a second tag while a session is active is refused by the engine`() = runBlocking {
        val port = RecordingPort()
        val registry = InMemoryNfcTagRegistry(
            listOf(registration(targetId = "group-1"), registration().copy(tokenHex = NfcPayload.hex(otherToken), targetId = "group-2")),
        )
        val groups = listOf(group("group-1"), group("group-2"))
        var now = 0L
        val coordinator = coordinator(registry, groups, port, now = { now })

        assertTrue(coordinator.onTagPayload(NfcPayload.encode(token)) is NfcTriggerOutcome.Started)

        port.result = NfcStartResult.Refused("Resume protection first.")
        now = 5_000L
        val second = coordinator.onTagPayload(NfcPayload.encode(otherToken))

        assertTrue(second is NfcTriggerOutcome.Refused)
        assertEquals("Resume protection first.", (second as NfcTriggerOutcome.Refused).message)
    }

    // 10. active session (engine refusal surfaced verbatim)
    @Test
    fun `an engine refusal is surfaced with the engine's own message`() = runBlocking {
        val port = RecordingPort(NfcStartResult.Refused("A session is already running."))
        val coordinator = coordinator(InMemoryNfcTagRegistry(listOf(registration())), listOf(group()), port)

        val outcome = coordinator.onTagPayload(NfcPayload.encode(token))
        assertTrue(outcome is NfcTriggerOutcome.Refused)
        assertEquals("A session is already running.", (outcome as NfcTriggerOutcome.Refused).message)
    }

    // 11. unresolved safety prerequisites
    @Test
    fun `an unresolved safety prerequisite refuses and starts nothing`() = runBlocking {
        val port = RecordingPort(NfcStartResult.Refused("Calling or Home safety could not be checked."))
        val coordinator = coordinator(InMemoryNfcTagRegistry(listOf(registration())), listOf(group()), port)

        val outcome = coordinator.onTagPayload(NfcPayload.encode(token))
        assertTrue(outcome is NfcTriggerOutcome.Refused)
        assertEquals(1, port.calls.size)   // the gate is consulted; no session is assumed started
    }

    // 13. reassignment
    @Test
    fun `reassignment changes which group a tag resolves to`() = runBlocking {
        val registry = InMemoryNfcTagRegistry(listOf(registration(targetId = "group-1")))
        val port = RecordingPort()
        val groups = listOf(group("group-1"), group("group-2"))
        var now = 0L
        val coordinator = coordinator(registry, groups, port, now = { now })

        assertEquals(null, registry.reassign(tokenHex, registration(targetId = "group-2")))
        now = 10_000L
        coordinator.onTagPayload(NfcPayload.encode(token))

        assertEquals(listOf("group-2" to "Bedroom Sleep"), port.calls)
    }

    // 14. no live-selection fallback
    @Test
    fun `a missing target never falls back to another saved group`() = runBlocking {
        val port = RecordingPort()
        val coordinator = coordinator(
            InMemoryNfcTagRegistry(listOf(registration(targetId = "missing"))),
            listOf(group("group-1"), group("group-2")),
            port,
        )

        assertEquals(NfcTriggerOutcome.NoOpDeletedTarget, coordinator.onTagPayload(NfcPayload.encode(token)))
        assertTrue("no fallback group may be used", port.calls.isEmpty())
    }

    // 15. start-only API surface
    @Test
    fun `the session port exposes exactly one operation`() {
        assertEquals(1, NfcSessionStartPort::class.java.declaredMethods.size)
        val names = NfcSessionStartPort::class.java.declaredMethods.map { it.name }
        assertEquals(listOf("start"), names)
    }

    // AUD-3: the commitment engine requires apps; a websites-only selection must not reach it.
    @Test
    fun `a domain-only group is refused before the engine is asked`() = runBlocking {
        val port = RecordingPort()
        val websitesOnly = AppGroup(
            id = "group-1",
            name = "Sites only",
            apps = emptySet(),
            domains = setOf(com.flint.peakfocus.core.model.DomainRef("example.com")),
        )
        val coordinator = coordinator(
            InMemoryNfcTagRegistry(listOf(registration())), listOf(websitesOnly), port,
        )

        assertEquals(NfcTriggerOutcome.RefusedEmptySelection, coordinator.onTagPayload(NfcPayload.encode(token)))
        assertTrue("the engine must not be asked", port.calls.isEmpty())
    }

    // AUD-4: the engine reports contract failures by throwing; that must become a refusal.
    @Test
    fun `an exception from the engine becomes a refusal, never a success`() = runBlocking {
        val throwingPort = object : NfcSessionStartPort {
            override suspend fun start(group: AppGroup, registration: NfcTagRegistration): NfcStartResult =
                throw IllegalArgumentException("apps required")
        }
        val coordinator = NfcTriggerCoordinator(
            InMemoryNfcTagRegistry(listOf(registration())),
            { listOf(group()) },
            throwingPort,
            2_000L,
            { 0L },
        )

        val outcome = coordinator.onTagPayload(NfcPayload.encode(token))

        assertTrue("a thrown engine failure is not success", outcome is NfcTriggerOutcome.Refused)
        assertEquals(
            "Couldn't start the session. Nothing was changed.",
            (outcome as NfcTriggerOutcome.Refused).message,
        )
    }

    // A-1: cancellation must propagate, never degrade into a refusal or a success.
    @Test
    fun `a cancellation from the session path propagates unchanged and persists nothing`() = runBlocking {
        val cancellation = kotlin.coroutines.cancellation.CancellationException("user left the screen")
        val registry = InMemoryNfcTagRegistry(listOf(registration()))
        val before = registry.all()

        val port = object : NfcSessionStartPort {
            override suspend fun start(group: AppGroup, registration: NfcTagRegistration): NfcStartResult {
                throw cancellation
            }
        }
        val coordinator = NfcTriggerCoordinator(
            registry = registry,
            groups = { listOf(group()) },
            session = port,
            debounceMs = 2_000L,
            nowMs = { 0L },
        )

        try {
            val outcome = coordinator.onTagPayload(NfcPayload.encode(token))
            org.junit.Assert.fail("cancellation must escape, but returned $outcome")
        } catch (thrown: kotlin.coroutines.cancellation.CancellationException) {
            // Identity is preserved: it is the same instance, not a wrapper and not a refusal.
            org.junit.Assert.assertSame("the original cancellation must propagate", cancellation, thrown)
        }

        // No session was persisted and no success was emitted (we never returned an outcome).
        assertEquals(before, registry.all())
        assertTrue("registry must be untouched", registry.get(tokenHex) != null)
    }

    @Test
    fun `every outcome carries explanatory copy`() {
        val outcomes = listOf(
            NfcTriggerOutcome.Started("Bedroom"),
            NfcTriggerOutcome.NoOpUnknown,
            NfcTriggerOutcome.NoOpDisabled,
            NfcTriggerOutcome.NoOpDeletedTarget,
            NfcTriggerOutcome.NoOpAmbiguousTarget,
            NfcTriggerOutcome.RefusedEmptySelection,
            NfcTriggerOutcome.RefusedMalformed,
            NfcTriggerOutcome.RefusedDuplicateTap,
            NfcTriggerOutcome.Refused("engine said no"),
        )
        outcomes.forEach { assertNotNull(it.message()); assertFalse(it.message().isBlank()) }
    }

    /**
     * Two taps of the same sticker that overlap while the first is suspended inside the engine.
     * Both pass decode, and without an in-flight reservation both could pass the debounce check
     * before either records it. The first must start; the second must be refused.
     */
    @Test
    fun `overlapping taps of the same sticker cannot both start`() = runBlocking {
        val entered = CompletableDeferred<Unit>()
        val release = CompletableDeferred<Unit>()
        var starts = 0
        val port = object : NfcSessionStartPort {
            override suspend fun start(group: AppGroup, registration: NfcTagRegistration): NfcStartResult {
                starts++
                entered.complete(Unit)
                release.await()
                return NfcStartResult.Started
            }
        }
        val coordinator = NfcTriggerCoordinator(
            InMemoryNfcTagRegistry(listOf(registration())),
            { listOf(group()) },
            port,
            2_000L,
            { 1_000L },
        )

        val first = async { coordinator.onTagPayload(NfcPayload.encode(token)) }
        entered.await() // the first tap is now parked inside the engine
        val second = coordinator.onTagPayload(NfcPayload.encode(token))
        release.complete(Unit)

        assertEquals("only one start may reach the engine", 1, starts)
        assertTrue("the parked tap still succeeds", first.await() is NfcTriggerOutcome.Started)
        assertEquals(NfcTriggerOutcome.RefusedDuplicateTap, second)
    }
}
