import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val releaseSigningPropertiesFile = rootProject.file("key.properties")
val releaseSigningProperties = Properties().apply {
    if (releaseSigningPropertiesFile.exists()) {
        releaseSigningPropertiesFile.inputStream().use { load(it) }
    }
}

android {
    namespace = "com.massregister.mass_register"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        isCoreLibraryDesugaringEnabled = true
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "com.massregister.mass_register"
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        create("release") {
            keyAlias = releaseSigningProperties.getProperty("keyAlias")
            keyPassword = releaseSigningProperties.getProperty("keyPassword")
            storeFile = releaseSigningProperties.getProperty("storeFile")?.let { file(it) }
            storePassword = releaseSigningProperties.getProperty("storePassword")
        }
    }

    buildTypes {
        release {
            // Release builds must use the private upload keystore configured in
            // android/key.properties. Never fall back to the public debug key.
            signingConfig = signingConfigs.getByName("release")
        }
    }
}

dependencies {
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}

// Fail closed when someone requests a release artifact without a complete,
// existing upload keystore. Debug builds remain usable without signing secrets.
gradle.taskGraph.whenReady {
    val releaseArtifactRequested = allTasks.any { task ->
        task.name.contains("Release", ignoreCase = true) &&
            (task.name.startsWith("assemble", ignoreCase = true) ||
                task.name.startsWith("bundle", ignoreCase = true) ||
                task.name.startsWith("package", ignoreCase = true))
    }
    if (releaseArtifactRequested) {
        val requiredProperties = listOf("keyAlias", "keyPassword", "storeFile", "storePassword")
        val missingProperties = requiredProperties.filter {
            releaseSigningProperties.getProperty(it).isNullOrBlank()
        }
        require(missingProperties.isEmpty()) {
            "Release signing is not configured. Copy android/key.properties.example to " +
                "android/key.properties and fill in all required values. Missing: " +
                missingProperties.joinToString(", ")
        }
        val configuredKeystore = file(releaseSigningProperties.getProperty("storeFile"))
        require(configuredKeystore.isFile) {
            "Release keystore does not exist at: ${configuredKeystore.absolutePath}"
        }
    }
}
