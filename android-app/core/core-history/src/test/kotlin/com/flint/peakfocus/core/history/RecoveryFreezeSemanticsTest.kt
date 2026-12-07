package com.flint.peakfocus.core.history

import com.flint.peakfocus.core.model.AppRef
import com.flint.peakfocus.core.model.BlockRule
import com.flint.peakfocus.core.model.BlockTargets
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The recovery freeze must describe the *combined blocking policy*, not a union of raw
 * selections. A block-list rule blocks its apps; an allow-list rule blocks everything else,
 * so mixing the two as one block list would invert the user's exceptions (Devin review).
 */
class RecoveryFreezeSemanticsTest {
    private fun rule(id: String, apps: Set<String>, allowList: Boolean = false) = BlockRule(
        id = id,
        name = id,
        targets = BlockTargets(apps = apps.mapTo(mutableSetOf()) { AppRef(it) }, allowListMode = allowList),
    )

    @Test fun blockOnlyRulesUnionIntoABlockList() {
        val (packages, allowList) = FocusHistoryBridge.establishedProtectionPackages(
            listOf(rule("a", setOf("com.social")), rule("b", setOf("com.video"))),
        )
        assertEquals(setOf("com.social", "com.video"), packages.toSet())
        assertFalse(allowList)
    }

    @Test fun allowListWinsOverAUnionOfRawSelections() {
        // Sleep allows Music; another rule blocks Social. The effective policy is
        // "everything except Music" (Social is already outside the allow list), which is an
        // allow-list Timer with Music - never a block list of Music + Social.
        val (packages, allowList) = FocusHistoryBridge.establishedProtectionPackages(
            listOf(rule("sleep", setOf("com.music"), allowList = true), rule("social", setOf("com.social"))),
        )
        assertTrue(allowList)
        assertEquals(listOf("com.music"), packages)
    }

    @Test fun multipleAllowListsIntersect() {
        val (packages, allowList) = FocusHistoryBridge.establishedProtectionPackages(
            listOf(
                rule("a", setOf("com.music", "com.podcasts"), allowList = true),
                rule("b", setOf("com.music", "com.video"), allowList = true),
            ),
        )
        assertTrue(allowList)
        assertEquals(listOf("com.music"), packages)
    }

    @Test fun anExplicitBlockSubtractsFromTheAllowList() {
        val (packages, allowList) = FocusHistoryBridge.establishedProtectionPackages(
            listOf(rule("allow", setOf("com.music", "com.video"), allowList = true), rule("block", setOf("com.video"))),
        )
        assertTrue(allowList)
        assertEquals(listOf("com.music"), packages)
    }

    @Test fun unrepresentablePolicyDeclinesToBind() {
        // The only allowed app is also explicitly blocked: no valid Timer can express this.
        val (packages, allowList) = FocusHistoryBridge.establishedProtectionPackages(
            listOf(rule("allow", setOf("com.music"), allowList = true), rule("block", setOf("com.music"))),
        )
        assertTrue("an empty allow list would block everything, so the caller must decline", allowList)
        assertTrue(packages.isEmpty())
    }

    @Test fun noPermanentRulesIsEmptyBlockList() {
        val (packages, allowList) = FocusHistoryBridge.establishedProtectionPackages(emptyList())
        assertTrue(packages.isEmpty())
        assertFalse(allowList)
    }
}
