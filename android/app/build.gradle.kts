import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "com.nudge.app.nudge"
    // tor-android pide compilar contra Android 37.2 o más. Solo afecta la
    // compilación, no en qué teléfonos funciona (eso lo decide minSdk).
    compileSdk {
        version = release(37) { minorApiLevel = 2 }
    }
    ndkVersion = flutter.ndkVersion

    compileOptions {
        isCoreLibraryDesugaringEnabled = true
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "com.nudge.app.nudge"
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    // Firma propia: android/key.properties (no se sube a GitHub) con
    // storeFile, storePassword, keyAlias y keyPassword. Sin ese archivo, el
    // APK release se firma con la llave de pruebas y avisa al compilar.
    val keyProps = Properties().apply {
        val f = rootProject.file("key.properties")
        if (f.exists()) f.inputStream().use { load(it) }
    }
    val hasReleaseKey = keyProps.getProperty("storeFile") != null

    signingConfigs {
        if (hasReleaseKey) {
            create("release") {
                storeFile = file(keyProps.getProperty("storeFile"))
                storePassword = keyProps.getProperty("storePassword")
                keyAlias = keyProps.getProperty("keyAlias")
                keyPassword = keyProps.getProperty("keyPassword")
            }
        }
    }

    buildTypes {
        release {
            proguardFiles("proguard-rules.pro")
            if (hasReleaseKey) {
                signingConfig = signingConfigs.getByName("release")
            } else {
                logger.warn("Nudge: falta android/key.properties, el APK release usa la firma de pruebas.")
                signingConfig = signingConfigs.getByName("debug")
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
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")
    // Modo protegido: Tor (Guardian Project) y transportes que lo disfrazan
    // (Snowflake, obfs4, WebTunnel). Ver TorBridge.kt.
    implementation("info.guardianproject:tor-android:0.4.9.18.1")
    implementation("com.netzarchitekten:IPtProxy:5.10.0")
}