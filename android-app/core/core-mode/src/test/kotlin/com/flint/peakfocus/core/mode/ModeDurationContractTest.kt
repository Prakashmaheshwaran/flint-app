package com.flint.peakfocus.core.mode

import com.flint.peakfocus.blocking.engine.isValidNewSessionDuration
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class ModeDurationContractTest {

    @Test
    fun `every built-in duration is a valid session length`() {
        MODE_TEMPLATES.forEach { template ->
            (template.durationOptions + template.defaultDurationMinutes).forEach { minutes ->
                assertTrue(
                    "${template.name}: $minutes min",
                    isValidNewSessionDuration(minutes * 60_000L),
                )
            }
        }
    }

    @Test
    fun `mode bounds stay inside the session contract`() {
        assertTrue(isValidNewSessionDuration(Mode.MIN_DURATION_MINUTES * 60_000L))
        assertTrue(isValidNewSessionDuration(Mode.MAX_DURATION_MINUTES * 60_000L))
        assertFalse(isValidNewSessionDuration((Mode.MAX_DURATION_MINUTES + 5) * 60_000L))
    }
}
