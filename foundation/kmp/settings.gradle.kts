pluginManagement {
    repositories {
        gradlePluginPortal()
        mavenCentral()
    }
}

dependencyResolutionManagement {
    repositories {
        mavenCentral()
    }
    versionCatalogs {
        create("libs") {
            version("kotlin", "2.3.21")
            version("coroutines", "1.10.2")
            version("atomicfu", "0.28.0")
            version("serialization", "1.9.0")
            library("coroutines-core", "org.jetbrains.kotlinx", "kotlinx-coroutines-core").versionRef("coroutines")
            library("atomicfu", "org.jetbrains.kotlinx", "atomicfu").versionRef("atomicfu")
            library("serialization-json", "org.jetbrains.kotlinx", "kotlinx-serialization-json").versionRef("serialization")
            library("kotlin-test", "org.jetbrains.kotlin", "kotlin-test").versionRef("kotlin")
            plugin("kotlin-multiplatform", "org.jetbrains.kotlin.multiplatform").versionRef("kotlin")
            plugin("kotlin-serialization", "org.jetbrains.kotlin.plugin.serialization").versionRef("kotlin")
        }
    }
}

rootProject.name = "dca-foundation"
