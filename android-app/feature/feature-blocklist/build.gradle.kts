plugins {
    alias(libs.plugins.android.library)
    alias(libs.plugins.kotlin.android)
    alias(libs.plugins.kotlin.compose)
}

// Compose UI: pick apps/sites, schedules, time & open limits, and per-rule break level.
// Owner: A-BLOCKLIST-UI. Exposes a public @Composable entry point (BlocklistScreen) for A-VERIFY
// to wire into nav. Persists exclusively through core-datastore (BlockRulesStore / LimitsStore /
// FocusStateStore); the draft/validation/summary logic is pure Kotlin — see src/test.

android {
    namespace = "com.flint.peakfocus.feature.blocklist"
    compileSdk = 35
    defaultConfig { minSdk = 23 }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    kotlinOptions { jvmTarget = "17" }
    buildFeatures { compose = true }
    testOptions { unitTests { isIncludeAndroidResources = true } }
}

dependencies {
    implementation(project(":core:core-common"))
    implementation(project(":core:core-model"))
    implementation(project(":core:core-datastore"))
    implementation(project(":core:core-nfc"))   // NFC session-start port
    implementation(project(":core:core-history"))
    implementation(project(":blocking:blocking-engine"))
    implementation(project(":blocking:blocking-overlay")) // read-only per-target protection (C6)
    implementation(project(":permissions:permissions-special"))
    implementation(platform(libs.androidx.compose.bom))
    implementation(libs.androidx.ui)
    implementation(libs.androidx.ui.tooling.preview)
    implementation(libs.androidx.material3)
    implementation(libs.androidx.activity.compose)
    implementation(libs.androidx.lifecycle.runtime.compose)
    implementation(libs.androidx.lifecycle.viewmodel.compose)
    implementation(libs.androidx.core.ktx)
    implementation(libs.kotlinx.coroutines.android)
    debugImplementation(libs.androidx.ui.tooling)
    debugImplementation(libs.androidx.ui.test.manifest)
    testImplementation(libs.junit)
    testImplementation(libs.kotlinx.coroutines.test)
    testImplementation(libs.androidx.datastore.preferences)
    // Compose UI tests need the test-only ComponentActivity manifest, which is debug-only, so
    // this source set and these dependencies are limited to the debug unit-test variant.
    testDebugImplementation(libs.androidx.junit)
    testDebugImplementation(libs.androidx.ui.test.junit4)
    testDebugImplementation(libs.robolectric)
}
