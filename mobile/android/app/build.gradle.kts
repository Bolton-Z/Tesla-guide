import java.io.File
import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val localProps = Properties().apply {
    val localPropsFile = rootProject.file("local.properties")
    if (localPropsFile.exists()) {
        localPropsFile.inputStream().use { load(it) }
    }
}

val releaseKeyPropsFile: File? = listOf(
    File("/home/antigravity/.android-keys/key.properties"),
    rootProject.file("key.properties"),
).firstOrNull { it.exists() }

val releaseKeyProps = Properties().apply {
    releaseKeyPropsFile?.inputStream()?.use { load(it) }
}

val releaseStoreFile: File? = releaseKeyProps.getProperty("storeFile")
    ?.takeIf { it.isNotBlank() }
    ?.let { File(it) }
    ?.takeIf { it.exists() }

val amapAndroidApiKey: String =
    System.getenv("AMAP_ANDROID_API_KEY")?.takeIf { it.isNotBlank() }
        ?: localProps.getProperty("amap.android.apiKey")?.takeIf { it.isNotBlank() }
        ?: ""

android {
    namespace = "com.twanjia.tesla_cockpit"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "com.twanjia.tesla_cockpit"
        minSdk = maxOf(flutter.minSdkVersion, 23)
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        manifestPlaceholders["AMAP_ANDROID_API_KEY"] = amapAndroidApiKey
        val splitPerAbiEnabled =
            project.findProperty("split-per-abi")?.toString()?.toBoolean() == true
        if (!splitPerAbiEnabled) {
            ndk {
                abiFilters += listOf("arm64-v8a", "armeabi-v7a")
            }
        }
    }

    packaging {
        jniLibs {
            pickFirsts += listOf("**/libc++_shared.so")
        }
    }

    signingConfigs {
        if (releaseStoreFile != null) {
            create("release") {
                storeFile = releaseStoreFile
                storePassword = releaseKeyProps.getProperty("storePassword")
                keyAlias = releaseKeyProps.getProperty("keyAlias")
                keyPassword = releaseKeyProps.getProperty("keyPassword")
            }
        }
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.findByName("release")
                ?: signingConfigs.getByName("debug")
            isMinifyEnabled = false
            isShrinkResources = false
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro",
            )
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}

dependencies {
    implementation("com.amap.api:navi-3dmap-location-search:11.3.300_3dmap11.3.300_loc11.3.300_sea9.8.1")
}
