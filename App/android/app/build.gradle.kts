import java.util.Base64

plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val bleDefine = Base64.getEncoder().encodeToString(
    "CHIRP_ANDROID_BLE_PROBE=true".toByteArray(Charsets.UTF_8)
)
val enableRealBle = bleDefine in providers.gradleProperty("dart-defines").orNull.orEmpty().split(',')

android {
    namespace = "com.chirpcanvas.chirpcanvas"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion
    buildFeatures { buildConfig = true }

    if (enableRealBle) {
        sourceSets.matching { it.name == "release" || it.name == "profile" }.configureEach {
            manifest.srcFile("src/ble/AndroidManifest.xml")
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlinOptions {
        jvmTarget = JavaVersion.VERSION_17.toString()
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = if (enableRealBle) "com.chirpcanvas.chirpcanvas.ble"
            else "com.chirpcanvas.chirpcanvas"
        buildConfigField("boolean", "REAL_BLE_ENABLED", enableRealBle.toString())
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    buildTypes {
        release {
            // TODO: Add your own signing config for the release build.
            // Signing with the debug keys for now, so `flutter run --release` works.
            signingConfig = signingConfigs.getByName("debug")
        }
    }
}

flutter {
    source = "../.."
}
