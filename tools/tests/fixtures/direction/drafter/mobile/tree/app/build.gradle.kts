plugins {
    id("com.android.application") version "8.7.0"
}

android {
    defaultConfig {
        minSdk = 26
        targetSdk = 35
    }
}

dependencies {
    implementation(project(":core-storage"))
    implementation("androidx.room:room-runtime:2.6.1")
}
