package com.flint.peakfocus.core.mode

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class ModeRecommenderTest {

    private val study = MODE_TEMPLATES.first { it.templateId == "study" }
    private val protectedPackages = ModeProtectedApps.floor("com.flint.peakfocus")

    private fun candidate(
        packageName: String,
        label: String = packageName,
        category: ModeAppCategory = ModeAppCategory.UNKNOWN,
    ) = AppCandidate(packageName = packageName, label = label, category = category)

    @Test
    fun `only categories the mode suggests are returned`() {
        val inventory = listOf(
            candidate("social.app", "Social", ModeAppCategory.SOCIAL),
            candidate("video.app", "Video", ModeAppCategory.VIDEO),
            candidate("game.app", "Game", ModeAppCategory.GAMES),
            candidate("music.app", "Music", ModeAppCategory.AUDIO),
            candidate("docs.app", "Docs", ModeAppCategory.PRODUCTIVITY),
        )

        val suggested = ModeRecommender.recommend(study, inventory, protectedPackages)

        assertEquals(listOf("social.app", "video.app", "game.app"), suggested.map { it.packageName })
    }

    @Test
    fun `unknown categories are never suggested`() {
        val inventory = listOf(candidate("mystery.app", "Mystery"))

        assertTrue(ModeRecommender.recommend(study, inventory, protectedPackages).isEmpty())
    }

    @Test
    fun `the curated map takes precedence over the platform category`() {
        val inventory = listOf(
            candidate("com.spotify.music", "Spotify", ModeAppCategory.SOCIAL),
        )

        assertTrue(ModeRecommender.recommend(study, inventory, protectedPackages).isEmpty())
    }

    @Test
    fun `protected apps are never suggested even when classified as social`() {
        val inventory = listOf(
            candidate("com.android.dialer", "Phone", ModeAppCategory.SOCIAL),
            candidate("social.app", "Social", ModeAppCategory.SOCIAL),
        )

        val suggested = ModeRecommender.recommend(study, inventory, protectedPackages)

        assertEquals(listOf("social.app"), suggested.map { it.packageName })
    }

    @Test
    fun `ordering follows the template category order then label`() {
        val inventory = listOf(
            candidate("game.b", "Bravo", ModeAppCategory.GAMES),
            candidate("video.a", "Alpha", ModeAppCategory.VIDEO),
            candidate("social.z", "Zulu", ModeAppCategory.SOCIAL),
            candidate("social.a", "Alpha", ModeAppCategory.SOCIAL),
        )

        val suggested = ModeRecommender.recommend(study, inventory, protectedPackages)

        assertEquals(
            listOf("social.a", "social.z", "video.a", "game.b"),
            suggested.map { it.packageName },
        )
    }

    @Test
    fun `suggestions are capped`() {
        val inventory = (1..20).map { index ->
            candidate("social.app$index", "App %02d".format(index), ModeAppCategory.SOCIAL)
        }

        val suggested = ModeRecommender.recommend(study, inventory, protectedPackages)

        assertEquals(ModeRecommender.MAX_SUGGESTIONS, suggested.size)
    }

    @Test
    fun `a limit above the maximum is capped`() {
        val inventory = socialInventory(20)

        val suggested = ModeRecommender.recommend(study, inventory, protectedPackages, limit = 100)

        assertEquals(ModeRecommender.MAX_SUGGESTIONS, suggested.size)
    }

    @Test
    fun `a limit equal to the maximum is honored`() {
        val suggested = ModeRecommender.recommend(
            study,
            socialInventory(20),
            protectedPackages,
            limit = ModeRecommender.MAX_SUGGESTIONS,
        )

        assertEquals(ModeRecommender.MAX_SUGGESTIONS, suggested.size)
    }

    @Test
    fun `a limit below the maximum is honored`() {
        val suggested = ModeRecommender.recommend(study, socialInventory(20), protectedPackages, limit = 3)

        assertEquals(3, suggested.size)
    }

    @Test
    fun `a negative limit yields nothing`() {
        assertTrue(
            ModeRecommender.recommend(study, socialInventory(3), protectedPackages, limit = -1).isEmpty(),
        )
    }

    @Test
    fun `runtime protected packages are never recommended`() {
        val inventory = listOf(candidate("com.oem.dialer", "Dialer", ModeAppCategory.SOCIAL))
        val floor = ModeProtectedApps.floor("com.flint.peakfocus", setOf("com.oem.dialer"))

        assertTrue(ModeRecommender.recommend(study, inventory, floor).isEmpty())
    }

    @Test
    fun `already selected apps are excluded`() {
        val inventory = listOf(candidate("social.app", "Social", ModeAppCategory.SOCIAL))

        val suggested = ModeRecommender.recommend(
            study,
            inventory,
            protectedPackages,
            alreadySelected = setOf("social.app"),
        )

        assertTrue(suggested.isEmpty())
    }

    @Test
    fun `duplicate packages collapse to one suggestion`() {
        val inventory = listOf(
            candidate("social.app", "Social", ModeAppCategory.SOCIAL),
            candidate("social.app", "Social duplicate", ModeAppCategory.SOCIAL),
        )

        assertEquals(1, ModeRecommender.recommend(study, inventory, protectedPackages).size)
    }

    @Test
    fun `a blank label falls back to the package name`() {
        val inventory = listOf(candidate("social.app", "  ", ModeAppCategory.SOCIAL))

        val suggested = ModeRecommender.recommend(study, inventory, protectedPackages)

        assertEquals("social.app", suggested.single().label)
    }

    @Test
    fun `an empty inventory yields nothing`() {
        assertTrue(ModeRecommender.recommend(study, emptyList(), protectedPackages).isEmpty())
    }

    @Test
    fun `a non-positive limit yields nothing`() {
        val inventory = listOf(candidate("social.app", "Social", ModeAppCategory.SOCIAL))

        assertTrue(ModeRecommender.recommend(study, inventory, protectedPackages, limit = 0).isEmpty())
    }

    private fun socialInventory(count: Int): List<AppCandidate> =
        (1..count).map { index ->
            candidate("social.app$index", "App %02d".format(index), ModeAppCategory.SOCIAL)
        }
}
