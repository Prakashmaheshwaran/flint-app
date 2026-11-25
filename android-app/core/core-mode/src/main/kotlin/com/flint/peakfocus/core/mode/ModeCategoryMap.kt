package com.flint.peakfocus.core.mode

/**
 * Reviewed package-to-category data for on-device suggestions.
 *
 * A package absent here falls back to the platform category; it is never guessed from its name.
 * The map is deliberately small, static, and free of network access so the same input always
 * produces the same recommendation.
 */
object ModeCategoryMap {

    private val CATEGORIES: Map<String, ModeAppCategory> = mapOf(
        // Social feeds and short-form video
        "com.instagram.android" to ModeAppCategory.SOCIAL,
        "com.facebook.katana" to ModeAppCategory.SOCIAL,
        "com.facebook.lite" to ModeAppCategory.SOCIAL,
        "com.twitter.android" to ModeAppCategory.SOCIAL,
        "com.zhiliaoapp.musically" to ModeAppCategory.SOCIAL,
        "com.ss.android.ugc.trill" to ModeAppCategory.SOCIAL,
        "com.snapchat.android" to ModeAppCategory.SOCIAL,
        "com.reddit.frontpage" to ModeAppCategory.SOCIAL,
        "com.linkedin.android" to ModeAppCategory.SOCIAL,
        "com.pinterest" to ModeAppCategory.SOCIAL,
        "com.tumblr" to ModeAppCategory.SOCIAL,
        "com.bereal.ft" to ModeAppCategory.SOCIAL,
        "com.instagram.barcelona" to ModeAppCategory.SOCIAL,
        "xyz.blueskyweb.app" to ModeAppCategory.SOCIAL,

        // Long-form and streaming video
        "com.google.android.youtube" to ModeAppCategory.VIDEO,
        "com.google.android.apps.youtube.kids" to ModeAppCategory.VIDEO,
        "com.netflix.mediaclient" to ModeAppCategory.VIDEO,
        "com.amazon.avod.thirdpartyclient" to ModeAppCategory.VIDEO,
        "com.disney.disneyplus" to ModeAppCategory.VIDEO,
        "com.hulu.plus" to ModeAppCategory.VIDEO,
        "tv.twitch.android.app" to ModeAppCategory.VIDEO,
        "com.crunchyroll.crunchyroid" to ModeAppCategory.VIDEO,
        "com.vimeo.android.videoapp" to ModeAppCategory.VIDEO,

        // Games
        "com.roblox.client" to ModeAppCategory.GAMES,
        "com.mojang.minecraftpe" to ModeAppCategory.GAMES,
        "com.supercell.clashofclans" to ModeAppCategory.GAMES,
        "com.supercell.clashroyale" to ModeAppCategory.GAMES,
        "com.king.candycrushsaga" to ModeAppCategory.GAMES,
        "com.innersloth.spacemafia" to ModeAppCategory.GAMES,
        "com.miHoYo.GenshinImpact" to ModeAppCategory.GAMES,
        "com.tencent.ig" to ModeAppCategory.GAMES,
        "com.activision.callofduty.shooter" to ModeAppCategory.GAMES,
        "com.ea.game.pvz2_row" to ModeAppCategory.GAMES,

        // News and reading feeds
        "com.google.android.apps.magazines" to ModeAppCategory.NEWS,
        "com.flipboard.app" to ModeAppCategory.NEWS,
        "com.medium.reader" to ModeAppCategory.NEWS,
        "com.nytimes.android" to ModeAppCategory.NEWS,
        "com.washingtonpost.android" to ModeAppCategory.NEWS,
        "bbc.mobile.news.ww" to ModeAppCategory.NEWS,
        "com.cnn.mobile.android.phone" to ModeAppCategory.NEWS,

        // Shopping
        "com.amazon.mShop.android.shopping" to ModeAppCategory.SHOPPING,
        "com.ebay.mobile" to ModeAppCategory.SHOPPING,
        "com.etsy.android" to ModeAppCategory.SHOPPING,
        "com.alibaba.aliexpresshd" to ModeAppCategory.SHOPPING,
        "com.zzkko" to ModeAppCategory.SHOPPING,

        // Messaging
        "com.whatsapp" to ModeAppCategory.MESSAGING,
        "org.telegram.messenger" to ModeAppCategory.MESSAGING,
        "com.facebook.orca" to ModeAppCategory.MESSAGING,
        "com.viber.voip" to ModeAppCategory.MESSAGING,
        "org.thoughtcrime.securesms" to ModeAppCategory.MESSAGING,

        // Audio, productivity, and maps are classified so they can be excluded from suggestions
        "com.spotify.music" to ModeAppCategory.AUDIO,
        "com.google.android.apps.youtube.music" to ModeAppCategory.AUDIO,
        "com.pandora.android" to ModeAppCategory.AUDIO,
        "com.soundcloud.android" to ModeAppCategory.AUDIO,
        "com.audible.application" to ModeAppCategory.AUDIO,
        "com.apple.android.music" to ModeAppCategory.AUDIO,
        "com.google.android.gm" to ModeAppCategory.PRODUCTIVITY,
        "com.microsoft.office.outlook" to ModeAppCategory.PRODUCTIVITY,
        "com.slack" to ModeAppCategory.PRODUCTIVITY,
        "com.microsoft.teams" to ModeAppCategory.PRODUCTIVITY,
        "com.notion.id" to ModeAppCategory.PRODUCTIVITY,
        "com.todoist" to ModeAppCategory.PRODUCTIVITY,
        "com.google.android.calendar" to ModeAppCategory.PRODUCTIVITY,
        "com.google.android.apps.docs" to ModeAppCategory.PRODUCTIVITY,
        "com.google.android.apps.maps" to ModeAppCategory.MAPS,
        "com.waze" to ModeAppCategory.MAPS,
        "com.sygic.aura" to ModeAppCategory.MAPS,
    )

    fun categoryOf(packageName: String): ModeAppCategory? = CATEGORIES[packageName]
}
