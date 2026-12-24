import java.util.Properties

plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
}

val pairingKeyFile = rootProject.file("../macmic.key")
if (!pairingKeyFile.exists() || pairingKeyFile.readText().trim().isEmpty()) {
    throw GradleException("macmic.key bulunamadı. Önce ./build-android.sh çalıştırın veya proje kökünde 32 baytlık base64 anahtar oluşturun.")
}

val keystorePropertiesFile = rootProject.file("keystore.properties")
val keystoreProperties = Properties().apply {
    if (keystorePropertiesFile.exists()) {
        keystorePropertiesFile.inputStream().use { load(it) }
    }
}

android {
    namespace = "com.local.mic"
    compileSdk = 35

    defaultConfig {
        applicationId = "com.local.mic"
        minSdk = 24
        targetSdk = 35
        versionCode = 3
        versionName = "2.0"
        val secret = pairingKeyFile.readText().trim()
        buildConfigField("String", "PAIR_KEY", "\"" + secret + "\"")
    }

    buildFeatures { buildConfig = true }

    signingConfigs {
        if (keystorePropertiesFile.exists()) {
            create("release") {
                storeFile = rootProject.file(keystoreProperties.getProperty("storeFile"))
                storePassword = keystoreProperties.getProperty("storePassword")
                keyAlias = keystoreProperties.getProperty("keyAlias")
                keyPassword = keystoreProperties.getProperty("keyPassword")
            }
        }
    }

    buildTypes {
        getByName("release") {
            signingConfig = if (keystorePropertiesFile.exists()) {
                signingConfigs.getByName("release")
            } else {
                signingConfigs.getByName("debug")
            }
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
}

dependencies {
    implementation("androidx.appcompat:appcompat:1.7.0")
    implementation("androidx.activity:activity-ktx:1.9.3")
    implementation("com.google.android.material:material:1.12.0")
}
