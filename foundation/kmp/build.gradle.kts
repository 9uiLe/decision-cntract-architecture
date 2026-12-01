plugins {
    alias(libs.plugins.kotlin.multiplatform)
    alias(libs.plugins.kotlin.serialization)
}

kotlin {
    jvmToolchain(21)
    jvm()
    iosArm64()
    iosSimulatorArm64()

    sourceSets {
        commonMain.dependencies {
            api(libs.coroutines.core)
            implementation(libs.atomicfu)
        }
        jvmTest.dependencies {
            implementation(libs.kotlin.test)
            implementation(libs.serialization.json)
        }
    }
}

tasks.named<Test>("jvmTest") {
    systemProperty("dca.conformance", layout.projectDirectory.file("../conformance/scenarios.json").asFile.absolutePath)
}
