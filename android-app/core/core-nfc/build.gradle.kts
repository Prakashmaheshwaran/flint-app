plugins {
    alias(libs.plugins.kotlin.jvm)
}

// Pure-Kotlin NFC foundation: capability classification, foreground reader lifecycle and the
// approved 19-byte payload contract. No Android dependencies, so all of it is unit-testable on
// the JVM — mirroring :core:core-model.
//
// Scope (S1): these types decide *whether* scanning may run and *what* a tag looks like.
// They never resolve a tag to a rule and never start a session.

java {
    sourceCompatibility = JavaVersion.VERSION_17
    targetCompatibility = JavaVersion.VERSION_17
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

dependencies {
    implementation(project(":core:core-model"))   // AppGroup, used by target resolution
    testImplementation(libs.junit)
    testImplementation(libs.kotlinx.coroutines.test)
}
