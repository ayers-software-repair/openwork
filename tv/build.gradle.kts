// Copyright Ayers Electronics Inc. All rights reserved.
plugins {
    id("com.android.application") version "9.5.3"
}

android {
    namespace = "repair.ayers.howland.tv"
    compileSdk = 36
    defaultConfig {
        // Its own identifier, so a store lists it beside the phone app and neither replaces the other.
        applicationId = "repair.ayers.howland.tv"
        minSdk = 28
        targetSdk = 35
        versionCode = 1
        versionName = "0.1.0"
    }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    buildTypes {
        release {
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"))
        }
    }
    dependenciesInfo {
        includeInApk = false
        includeInBundle = false
    }
    lint {
        textReport = true
        abortOnError = true
    }
    testOptions {
        unitTests.all { it.testLogging { events("passed", "failed", "skipped") } }
    }
}

// The app itself has no library besides Kotlin's own. This one is for the tests.
dependencies {
    testImplementation("junit:junit:4.13.2")
}
