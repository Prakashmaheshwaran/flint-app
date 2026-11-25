package com.flint.peakfocus.core.mode

import com.flint.peakfocus.core.model.SafetyFloor

/**
 * Packages a mode must never suggest or block.
 *
 * [SafetyFloor] is the enforcement floor: system UI, permission recovery, and telephony or
 * emergency calling. The additions here cover surfaces that are essential but not engine-floor,
 * so recommendations and validation still refuse them: messaging, alarms, keyboards, and
 * authenticators.
 *
 * The static list is best-effort across OEMs. Callers that can resolve the device's default
 * messaging app, input method, or alarm handler should pass those through [floor] as well.
 */
object ModeProtectedApps {

    private val MESSAGING = setOf(
        "com.google.android.apps.messaging",
        "com.samsung.android.messaging",
        "com.android.mms",
        "com.android.messaging",
    )

    private val ALARMS = setOf(
        "com.google.android.deskclock",
        "com.android.deskclock",
        "com.samsung.android.app.clockpack",
        "com.sec.android.app.clockpackage",
    )

    private val KEYBOARDS = setOf(
        "com.google.android.inputmethod.latin",
        "com.android.inputmethod.latin",
        "com.samsung.android.honeyboard",
        "com.swiftkey.swiftkeyconfigurator",
    )

    private val AUTHENTICATORS = setOf(
        "com.google.android.apps.authenticator2",
        "com.authy.authy",
        "com.azure.authenticator",
    )

    /** Product-level exclusions, merged with the enforcement floor by [floor]. */
    val ESSENTIAL_PACKAGES: Set<String> = MESSAGING + ALARMS + KEYBOARDS + AUTHENTICATORS

    fun floor(selfPackage: String, runtimeSurfaces: Set<String> = emptySet()): Set<String> =
        SafetyFloor.STATIC_PACKAGES + ESSENTIAL_PACKAGES + selfPackage + runtimeSurfaces

    fun isProtected(packageName: String, floor: Set<String>): Boolean =
        packageName.isBlank() || packageName in floor
}
