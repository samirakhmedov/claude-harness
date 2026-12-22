pluginManagement {
    repositories {
        google()
    }
}
plugins {
    id("org.gradle.toolchains.foojay-resolver-convention") version "0.9.0"
}
rootProject.name = "sample"
include(":app", ":core-lib")
// include(":commented-out")
include(
    "legacy",
)
project(":legacy").projectDir = file("modules/legacy")
