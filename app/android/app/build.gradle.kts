plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val uploadKeystorePath = System.getenv("ANDROID_KEYSTORE_PATH")
val uploadKeystorePassword = System.getenv("ANDROID_KEYSTORE_PASSWORD")
val uploadKeyAlias = System.getenv("ANDROID_KEY_ALIAS")
val uploadKeyPassword = System.getenv("ANDROID_KEY_PASSWORD")
val hasUploadSigning = listOf(
    uploadKeystorePath, uploadKeystorePassword, uploadKeyAlias, uploadKeyPassword,
).all { !it.isNullOrBlank() }

android {
    namespace = "jp.pdfnoapp.app"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        manifestPlaceholders["adMobAppId"] = providers.environmentVariable("ANDROID_ADMOB_APP_ID")
            .getOrElse("ca-app-pub-3940256099942544~3347511713")
        // 識別子は ADR-0006。変更は tool/set_app_id.py で行う（ストア初回登録後は変更不可）。
        applicationId = "jp.pdfnoapp.app"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
    }

    // Test Lab performance runs build the instrumentation APKs in profile mode.
    testBuildType = (project.findProperty("pdfTestBuildType") as String?) ?: "debug"

    // D-019: ship 64-bit only (arm64-v8a, x86_64 for Chromebooks). Build with
    // `--target-platform android-arm64,android-x64`; this exclusion is the
    // safety net, since Flutter's Gradle plugin adds its own ndk.abiFilters
    // for every target platform (and abiFilters conflict with --split-per-abi).
    // It applies to every build type, including the startup benchmark.
    packaging {
        jniLibs {
            excludes += "lib/armeabi-v7a/**"
        }
    }

    signingConfigs {
        if (hasUploadSigning) {
            create("upload") {
                storeFile = file(requireNotNull(uploadKeystorePath))
                storePassword = uploadKeystorePassword
                keyAlias = uploadKeyAlias
                keyPassword = uploadKeyPassword
            }
        }
    }

    buildTypes {
        release {
            proguardFiles("proguard-rules.pro")
            signingConfig = signingConfigs.getByName(if (hasUploadSigning) "upload" else "debug")
        }
        if (providers.gradleProperty("pdfStartupBenchmark").orNull == "true") {
            create("benchmark") {
                initWith(getByName("release"))
                isDebuggable = false
                signingConfig = signingConfigs.getByName("debug")
                matchingFallbacks += "release"
            }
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
    implementation("com.google.android.gms:play-services-mlkit-document-scanner:16.0.0")
    implementation("com.google.android.gms:play-services-mlkit-text-recognition-japanese:16.0.2")
    testImplementation("junit:junit:4.13.2")
    androidTestImplementation("androidx.test:runner:1.3.0")
    androidTestImplementation("androidx.test:rules:1.2.0")
    androidTestImplementation("androidx.test.espresso:espresso-core:3.3.0")
    androidTestImplementation("androidx.test.uiautomator:uiautomator:2.2.0")
}
