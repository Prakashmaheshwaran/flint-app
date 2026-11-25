package com.flint.peakfocus.core.mode

import com.flint.peakfocus.core.model.AppRef

/**
 * Chooses which installed apps to propose for a mode.
 *
 * Recommendations are proposals, not selections: nothing is blocked until the user accepts them.
 * Protected packages are removed before ranking so an essential app can never be offered, and the
 * ordering is fully deterministic (template category order, then label, then package) so the same
 * inventory always produces the same list. The result never exceeds [MAX_SUGGESTIONS], even when a
 * caller asks for more.
 */
object ModeRecommender {

    const val MAX_SUGGESTIONS = 12

    fun recommend(
        template: ModeTemplate,
        inventory: List<AppCandidate>,
        protectedPackages: Set<String>,
        alreadySelected: Set<String> = emptySet(),
        limit: Int = MAX_SUGGESTIONS,
    ): List<AppRef> {
        val effectiveLimit = limit.coerceIn(0, MAX_SUGGESTIONS)
        if (effectiveLimit == 0) return emptyList()
        val rank: Map<ModeAppCategory, Int> = template.suggestedCategories
            .withIndex()
            .associate { (index, category) -> category to index }

        return inventory.asSequence()
            .filter { it.packageName.isNotBlank() }
            .filterNot { it.packageName in protectedPackages }
            .filterNot { it.packageName in alreadySelected }
            .map { candidate -> candidate to (ModeCategoryMap.categoryOf(candidate.packageName) ?: candidate.category) }
            .filter { (_, category) -> category in rank }
            .sortedWith(
                compareBy<Pair<AppCandidate, ModeAppCategory>> { (_, category) -> rank.getValue(category) }
                    .thenBy(String.CASE_INSENSITIVE_ORDER) { (candidate, _) ->
                        candidate.label.ifBlank { candidate.packageName }
                    }
                    .thenBy { (candidate, _) -> candidate.packageName },
            )
            .distinctBy { (candidate, _) -> candidate.packageName }
            .take(effectiveLimit)
            .map { (candidate, _) ->
                AppRef(
                    packageName = candidate.packageName,
                    label = candidate.label.ifBlank { candidate.packageName },
                )
            }
            .toList()
    }
}
