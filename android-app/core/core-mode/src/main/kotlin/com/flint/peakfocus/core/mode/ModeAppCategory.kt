package com.flint.peakfocus.core.mode

/** Coarse classification used only to decide which apps a mode suggests. */
enum class ModeAppCategory {
    SOCIAL,
    VIDEO,
    GAMES,
    MESSAGING,
    NEWS,
    SHOPPING,
    AUDIO,
    PRODUCTIVITY,
    MAPS,
    ACCESSIBILITY,
    UNKNOWN,
}

/**
 * One launchable app as the recommender sees it.
 *
 * [category] carries a platform hint such as Android's declared application category. The curated
 * [ModeCategoryMap] takes precedence because declared categories are often undefined.
 */
data class AppCandidate(
    val packageName: String,
    val label: String,
    val category: ModeAppCategory = ModeAppCategory.UNKNOWN,
)
