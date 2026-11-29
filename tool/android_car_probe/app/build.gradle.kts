plugins { id("com.android.application") }

android {
    namespace = "dev.molia.carprobe"
    compileSdk = 37

    defaultConfig {
        applicationId = "dev.molia.carprobe"
        minSdk = 35
        targetSdk = 37
        versionCode = 1
        versionName = "1"
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
}

dependencies {
    // 与 flutter_media_session 3.3.0 的 Android 实现同一条 Media3 线。
    implementation("androidx.media3:media3-session:1.5.1")
}
