package com.flint.peakfocus.blocking.accessibility

import com.flint.peakfocus.core.model.EnforcementSignals
import org.junit.After
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner

/**
 * The system can interrupt an accessibility service's feedback without unbinding it. That state
 * cannot prove enforcement, so it must invalidate liveness immediately and fail a recovery
 * challenge closed until a fresh connection.
 */
@RunWith(RobolectricTestRunner::class)
class ServiceInterruptLivenessTest {
    @After fun tearDown() {
        ServiceLiveness.onDisconnected()
    }

    @Test fun interruptInvalidatesTheHeartbeatImmediately() {
        ServiceLiveness.onConnected()
        assertTrue(ServiceLiveness.isFresh())

        val service = Robolectric.buildService(FlintAccessibilityService::class.java).create().get()
        service.onInterrupt()

        assertFalse("an interrupted service can no longer prove enforcement", ServiceLiveness.isFresh())
    }

    @Test fun aFreshConnectionReArmsLiveness() {
        val service = Robolectric.buildService(FlintAccessibilityService::class.java).create().get()
        service.onInterrupt()
        assertFalse(ServiceLiveness.isFresh())

        ServiceLiveness.onConnected()
        assertTrue("only a new service instance re-arms liveness", ServiceLiveness.isFresh())
    }

    /**
     * An interrupt invalidates the enforcement *proof* but does not unbind the service. Tearing
     * down detection there left Path A enabled in Settings with nothing blocking until a
     * reconnect (Devin review), so the connection must survive while liveness fails closed.
     */
    @Test fun interruptKeepsPathAConnectedWhileInvalidatingLiveness() {
        val service = Robolectric.buildService(FlintAccessibilityService::class.java).create().get()
        FlintAccessibilityService::class.java
            .getDeclaredMethod("onServiceConnected")
            .apply { isAccessible = true }
            .invoke(service)
        assertTrue("the bound service registers Path A", EnforcementSignals.detectors.pathAConnected)

        service.onInterrupt()

        assertFalse("an interrupt cannot prove enforcement", ServiceLiveness.isFresh())
        assertTrue(
            "blocking machinery must stay armed across an interrupt",
            EnforcementSignals.detectors.pathAConnected,
        )
        service.onDestroy()
    }
}
