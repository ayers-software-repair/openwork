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
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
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
    buildFeatures {
        buildConfig = true
    }
    dependenciesInfo {
        includeInApk = false
        includeInBundle = false
    }
    lint {
        abortOnError = true
    }
    testOptions {
        unitTests.all { it.testLogging { events("passed", "failed", "skipped") } }
    }
}

dependencies {
    // Google's own TLS, the one inside newer Android. Android 9 has no TLS 1.3 without it.
    implementation("org.conscrypt:conscrypt-android:2.10.0")
    testImplementation("junit:junit:4.13.2")
    androidTestImplementation("androidx.test:runner:1.7.0")
}
