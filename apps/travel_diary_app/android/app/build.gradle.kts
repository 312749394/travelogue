import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val localProperties = Properties().apply {
    val propertiesFile = rootProject.file("local.properties")
    if (propertiesFile.exists()) {
        propertiesFile.inputStream().use { load(it) }
    }
}

android {
    namespace = "com.localfirst.travel_diary.travel_diary_app"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "com.localfirst.traveldiary"
        manifestPlaceholders["AMAP_API_KEY"] = localProperties.getProperty("amap.android.key", "")
        minSdk = 24
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        // é»è®¤åªä¿ç arm64-v8aï¼CI æ¨¡æå¨æµè¯é x86_64 æ¶å¯ç¨ ANDROID_ABI_FILTERS ç¯å¢åéè¦ç
        ndk {
            val abis = System.getenv("ANDROID_ABI_FILTERS")?.split(",")?.map { it.trim() }?.filter { it.isNotEmpty() }
                ?: listOf("arm64-v8a")
            // Flutter populates its supported ABI defaults before this block.
            // Replace them so third-party libraries follow the selected target.
            abiFilters.clear()
            abiFilters.addAll(abis)
        }
    }

    buildTypes {
        release {
            // A store release needs a private signing key supplied by the publisher.
            // The debug key keeps local release verification installable.
            signingConfig = signingConfigs.getByName("debug")
            // AMap loads Java classes and callbacks by name from native code.
            proguardFiles("proguard-rules.pro")
        }
    }
}

dependencies {
    implementation("com.amap.api:3dmap-location-search:10.1.200_loc6.4.9_sea9.7.4")
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}
