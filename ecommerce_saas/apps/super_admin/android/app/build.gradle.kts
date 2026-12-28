plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Super Admin has no google-services.json. Use its existing Android options
// to let FirebaseInitProvider create the default app before WorkManager runs.
val androidFirebaseOptions = providers.fileContents(
    layout.projectDirectory.file("../../lib/firebase_options.dart")
).asText.get().substringAfter("static const FirebaseOptions android = FirebaseOptions(").substringBefore(");")
fun androidFirebaseValue(key: String): String =
    requireNotNull(Regex("""\b$key:\s*'([^']+)'""").find(androidFirebaseOptions)?.groupValues?.get(1)) {
        "Missing Android Firebase field $key"
    }

android {
    namespace = "com.saas.ecommerce.super_admin"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlinOptions {
        jvmTarget = JavaVersion.VERSION_17.toString()
    }

    defaultConfig {
        resValue("string", "google_app_id", androidFirebaseValue("appId"))
        resValue("string", "google_api_key", androidFirebaseValue("apiKey"))
        resValue("string", "project_id", androidFirebaseValue("projectId"))
        resValue("string", "gcm_defaultSenderId", androidFirebaseValue("messagingSenderId"))
        resValue("string", "google_storage_bucket", androidFirebaseValue("storageBucket"))
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "com.saas.ecommerce.super_admin"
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
dependencies {
    implementation("androidx.work:work-runtime:2.8.1")
    implementation("com.google.firebase:firebase-auth:24.2.0")
}
