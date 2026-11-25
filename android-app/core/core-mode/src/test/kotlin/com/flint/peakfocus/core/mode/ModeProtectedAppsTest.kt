package com.flint.peakfocus.core.mode

import com.flint.peakfocus.core.model.SafetyFloor
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class ModeProtectedAppsTest {

    private val floor = ModeProtectedApps.floor("com.flint.peakfocus")

    @Test
    fun `the enforcement floor is always included`() {
        SafetyFloor.STATIC_PACKAGES.forEach { packageName ->
            assertTrue(packageName, packageName in floor)
        }
    }

    @Test
    fun `the app itself is protected`() {
        assertTrue("com.flint.peakfocus" in floor)
    }

    @Test
    fun `device surfaces supplied by the caller are protected`() {
        val withRuntime = ModeProtectedApps.floor(
            selfPackage = "com.flint.peakfocus",
            runtimeSurfaces = setOf("com.oem.launcher"),
        )
        assertTrue("com.oem.launcher" in withRuntime)
    }

    @Test
    fun `essential messaging alarms keyboards and authenticators are protected`() {
        listOf(
            "com.google.android.apps.messaging",
            "com.google.android.deskclock",
            "com.google.android.inputmethod.latin",
            "com.google.android.apps.authenticator2",
        ).forEach { packageName ->
            assertTrue(packageName, packageName in floor)
        }
    }

    @Test
    fun `an ordinary app is not protected`() {
        assertFalse(ModeProtectedApps.isProtected("com.instagram.android", floor))
    }

    @Test
    fun `a blank package counts as protected`() {
        assertTrue(ModeProtectedApps.isProtected("", floor))
        assertTrue(ModeProtectedApps.isProtected("   ", floor))
    }
}
