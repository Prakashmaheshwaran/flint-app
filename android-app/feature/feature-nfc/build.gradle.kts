plugins {
    alias(libs.plugins.android.library)
    alias(libs.plugins.kotlin.android)
    alias(libs.plugins.kotlin.compose)
}

// NFC scanning surface (S1). Foreground only.
//
// This module is the thin Android binding around :core:core-nfc:
//  - it reads the platform facts (feature flag, adapter presence, enabled state),
//  - it applies the pure reader-lifecycle commands to NfcAdapter,
//  - it renders the honest Available / Disabled / Unsupported states,
//  - and it decodes a discovered record with the approved payload contract.
//
// It deliberately does NOT resolve a tag to a rule, touch the blocking engine, or start a
// session. That is S3 work and is out of scope here.

android {
    namespace = "com.flint.peakfocus.feature.nfc"
    compileSdk = 35
    defaultConfig { minSdk = 23 }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    kotlinOptions { jvmTarget = "17" }
    buildFeatures { compose = true }
}

dependencies {
    implementation(project(":core:core-nfc"))
    implementation(project(":core:core-model"))   // AppGroup for target selection
    implementation(project(":core:core-common"))
    implementation(platform(libs.androidx.compose.bom))
    implementation(libs.androidx.ui)
    implementation(libs.androidx.material3)
    implementation(libs.androidx.lifecycle.runtime.compose)
    implementation(libs.androidx.activity.compose)
    testImplementation(libs.junit)
}
