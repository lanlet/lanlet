import java.security.KeyStore
import java.security.MessageDigest

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val packageId = System.getenv("LANLET_APPLICATION_ID") ?: error("Set LANLET_APPLICATION_ID to your own Android application ID")
require(packageId.matches(Regex("[a-z][a-z0-9_]*(\\.[a-z][a-z0-9_]*)+"))) { "Invalid LANLET_APPLICATION_ID" }

val productionKey = System.getenv("LANLET_RELEASE_KEYSTORE")?.takeIf { it.isNotBlank() }
val productionStorePassword = System.getenv("LANLET_RELEASE_STORE_PASSWORD")?.takeIf { it.isNotBlank() }
val productionAlias = System.getenv("LANLET_RELEASE_KEY_ALIAS")?.takeIf { it.isNotBlank() }
val productionKeyPassword = System.getenv("LANLET_RELEASE_KEY_PASSWORD")?.takeIf { it.isNotBlank() }
require(packageId != "dev.lanlet.app") { "Choose an independent application ID" }
require(listOf(productionKey, productionStorePassword, productionAlias, productionKeyPassword).all { !it.isNullOrBlank() }) {
    "Provide all four LANLET_RELEASE signing variables."
}
val keyStore = KeyStore.getInstance(KeyStore.getDefaultType())
file(requireNotNull(productionKey)).inputStream().use { keyStore.load(it, requireNotNull(productionStorePassword).toCharArray()) }
val certificate = requireNotNull(keyStore.getCertificate(productionAlias)) { "Signing alias has no certificate" }
val fingerprint = MessageDigest.getInstance("SHA-256").digest(certificate.encoded).joinToString("") { "%02x".format(it) }
require(fingerprint != "7d728f8633ae20c5dbc0c6c7f758217f718b444e5d85d6edd49fa2a846becb74") {
    "The official trial certificate cannot sign an independent build."
}

android {
    namespace = "dev.lanlet.app"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = packageId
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
    }

    signingConfigs {
        create("independent") {
            storeFile = file(requireNotNull(productionKey))
            storePassword = productionStorePassword
            keyAlias = productionAlias
            keyPassword = productionKeyPassword
        }
    }
    buildTypes {
        release {
            signingConfig = signingConfigs.getByName("independent")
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
    testImplementation("junit:junit:4.13.2")
}
