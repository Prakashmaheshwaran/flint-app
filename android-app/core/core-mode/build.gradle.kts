plugins {
    alias(libs.plugins.kotlin.jvm)
}

// Pure-Kotlin mode domain: built-in modes, validation, protected-app policy and the on-device
// recommender. No Android dependencies, so the whole module is unit-testable on the JVM.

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
    api(project(":core:core-model"))
    testImplementation(libs.junit)
    testImplementation(project(":blocking:blocking-engine"))
}
