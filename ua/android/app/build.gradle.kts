import java.util.Base64

plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
    id("com.google.gms.google-services")
}

val socialDefines = providers.gradleProperty("dart-defines").orNull.orEmpty()
    .split(",").filter { it.isNotEmpty() }.map {
        String(Base64.getDecoder().decode(it), Charsets.UTF_8)
    }.associate { it.substringBefore("=") to it.substringAfter("=") }

android {
    namespace = "com.saas.ecommerce.user_app"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }


    defaultConfig {
        val facebookId = socialDefines["FACEBOOK_APP_ID"] ?: "0"
        resValue("string", "buyer_facebook_id", "fb$facebookId")
        resValue("string", "buyer_facebook_token", socialDefines["FACEBOOK_CLIENT_TOKEN"] ?: "unconfigured")

        applicationId = socialDefines["STORE_PACKAGE"] ?: "com.saas.ecommerce.user_app.landan"
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        if (System.getenv("GD_STORE_KEY_FILE") != null) {
            create("customer") {
                storeFile = file(System.getenv("GD_STORE_KEY_FILE"))
                keyAlias = System.getenv("GD_STORE_KEY_ALIAS")
                storePassword = System.getenv("GD_STORE_KEY_PASSWORD")
                keyPassword = System.getenv("GD_STORE_ENTRY_PASSWORD")
            }
        }
    }

    buildTypes {
        release {
            signingConfig = if (socialDefines.containsKey("STORE_PACKAGE")) signingConfigs.getByName("customer") else signingConfigs.getByName("debug")
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro"
            )
        }
    }
}

flutter {
    source = "../.."
}
android.sourceSets.getByName("main").java.srcDir("../../../gd_health/order_android")
dependencies {
    implementation("androidx.work:work-runtime:2.8.1")
    implementation("com.google.firebase:firebase-auth:24.2.0")
    implementation("com.google.firebase:firebase-firestore:26.6.0")
}
