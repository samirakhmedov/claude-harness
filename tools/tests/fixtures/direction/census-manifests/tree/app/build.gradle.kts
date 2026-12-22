plugins {
    alias(libs.plugins.android.application)
    kotlin("jvm") version "2.5.0"
}

android {
    namespace = "com.example.app"
    compileSdk {
        version = release(36)
    }
    defaultConfig {
        minSdk = libs.versions.minSdk.get().toInt()
        targetSdk = 36
        buildConfigField("String", "QUOTE", "\"{\"")
    }
}

kotlin {
    jvmToolchain(17)
}

dependencies {
    implementation(project(":core-lib"))
    implementation(libs.androidx.compose.ui)
    testImplementation(libs.junit)
    // implementation("com.example:commented:1.0")
    implementation("com.squareup.okio:okio:3.9.0")
}
