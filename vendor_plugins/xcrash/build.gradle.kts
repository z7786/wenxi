plugins { id("com.android.library") }
android {
    namespace = "xcrash.lib"
    compileSdk = 36
    ndkVersion = "28.2.13676358"
    defaultConfig {
        minSdk = 23
        ndk { abiFilters += "arm64-v8a" }
        consumerProguardFiles("proguard-rules.pro")
    }
    externalNativeBuild {
        cmake { path = file("src/main/cpp/CMakeLists.txt"); version = "3.22.1" }
    }
    buildTypes { release { ndk { debugSymbolLevel = "FULL" } } }
}
