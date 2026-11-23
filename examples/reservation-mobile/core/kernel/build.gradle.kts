plugins {
    alias(libs.plugins.kotlin.multiplatform)
    alias(libs.plugins.android.kmp.library)
    alias(libs.plugins.detekt)
}

// 業務判断・Port・権限を持たない。識別子・時刻・契約の注釈・操作の実行など、Core が共有する仕組みを置く。
kotlin {
    android {
        namespace = "example.kernel"
        compileSdk = 37
        minSdk = 26
    }

    sourceSets {
        commonMain.dependencies {
            api(libs.coroutines.core)
        }
    }
}
