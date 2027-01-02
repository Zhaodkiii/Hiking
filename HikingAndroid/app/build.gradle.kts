import java.util.Properties

plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    id("org.jetbrains.kotlin.plugin.compose")
}

val googleClient = providers.gradleProperty("hikingGoogleWebClientId").orElse("").get()

require(
    googleClient.isEmpty() ||
        googleClient.matches(Regex("""[0-9]+-[a-zA-Z0-9_-]+\.apps\.googleusercontent\.com"""))
)

// Install the local MySQL build alongside the disposable demo without
// stopping a foreground recording or reusing its login.
val localDatabase = providers.gradleProperty("hikingLocalDatabase").orNull == "true"
// AMap keys are restricted to a package + signing certificate. Keep the two debug
// installs and the production package separate. Never print keys in Gradle output.
val mapSettings = Properties().apply {
    val file = File(System.getProperty("user.home"), ".config/hiking/maps.properties")
    if (file.isFile) file.inputStream().use { load(it) }
}
fun mapKey(name: String): String {
    val key = mapSettings.getProperty(name, "").trim()
    require(key.isEmpty() || key.matches(Regex("[A-Za-z0-9_-]{16,128}"))) { "Invalid key format for $name" }
    return key
}
// Same development mount as SupportAppEnvironment.debug on iOS.
val debugOrigin = "https://diary-dev.dreamwhale.top/hiking"
val devOrigin =
    providers
        .gradleProperty("hikingDebugUrl")
        .orElse(if (localDatabase) "http://127.0.0.1:18286" else debugOrigin)
        .get()
        .trimEnd('/')

require(
    devOrigin.matches(
        Regex(
            """(https://[a-zA-Z0-9.\-]+|http://(127\.0\.0\.1|10\.0\.2\.2|localhost))(:[0-9]+)?(/[a-zA-Z0-9_/-]+)?"""
        )
    )
)

val firebaseFields = mapOf(
    "FIREBASE_APP_ID" to "hikingFirebaseAppId",
    "FIREBASE_PROJECT" to "hikingFirebaseProject",
    "FIREBASE_SENDER" to "hikingFirebaseSender",
    "FIREBASE_API_KEY" to "hikingFirebaseApiKey"
).mapValues { providers.gradleProperty(it.value).orElse("").get() }
require(firebaseFields.values.all { it.isEmpty() } || firebaseFields.values.all { it.matches(Regex("[A-Za-z0-9:_-]+")) })
val pushEnvironment=providers.gradleProperty("hikingPushEnvironment").orElse("production").get()
require(pushEnvironment in listOf("sandbox","production"))

android {
    namespace = "cn.zhaodk.hiking"
    compileSdk = 36
    defaultConfig {
        firebaseFields.forEach { (field,value) -> buildConfigField("String",field,"\"$value\"") }
        buildConfigField("String","PUSH_ENVIRONMENT","\"$pushEnvironment\"")
        applicationId = "cn.zhaodk.DreamHua"
        manifestPlaceholders["appLabel"] = "@string/app_name"
        manifestPlaceholders["amapApiKey"] = mapKey("AMAP_ANDROID_RELEASE_KEY")
        buildConfigField("String", "ACCOUNT_BUNDLE", "\"cn.zhaodk.DreamHua\"")
        minSdk = 26
        targetSdk = 36
        versionCode = 2
        buildConfigField("String", "GOOGLE_CLIENT", "\"$googleClient\"")
        versionName = "1.6.3"
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
        buildConfigField("String", "API_ROOT", "\"https://hiking.dreamwhale.top/api/v1/\"")
    }
    buildTypes {
        create("preview") {
            initWith(getByName("release"))
            signingConfig = signingConfigs.getByName("debug")
            matchingFallbacks += listOf("release")
            manifestPlaceholders["amapApiKey"] = mapKey("AMAP_ANDROID_PREVIEW_KEY")
        }
        debug {
            buildConfigField("String","PUSH_ENVIRONMENT","\"sandbox\"")
            manifestPlaceholders["amapApiKey"] = mapKey(if (localDatabase) "AMAP_ANDROID_KEY" else "AMAP_ANDROID_DEV_KEY")
            applicationIdSuffix = if (localDatabase) ".local" else ".dev"
            if (localDatabase) {
                manifestPlaceholders["appLabel"] =
                    if (devOrigin == debugOrigin) "在路上 · 开发" else "在路上 · 本地"
            }
            buildConfigField("String", "API_ROOT", "\"$devOrigin/api/v1/\"")
        }
    }
    buildFeatures {
        compose = true
        buildConfig = true
    }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
}

kotlin { compilerOptions { jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17) } }

dependencies {
    implementation("com.google.zxing:core:3.5.3")
    implementation("com.google.firebase:firebase-messaging:24.1.1")
    implementation("androidx.camera:camera-camera2:1.4.2")
    implementation("androidx.camera:camera-view:1.4.2")
    implementation("androidx.camera:camera-core:1.4.2")
    implementation("androidx.camera:camera-lifecycle:1.4.2")
    implementation("androidx.credentials:credentials:1.6.0")
    implementation("androidx.credentials:credentials-play-services-auth:1.6.0")
    implementation("com.google.android.libraries.identity.googleid:googleid:1.2.0")
    implementation(platform("androidx.compose:compose-bom:2025.05.01"))
    implementation("androidx.activity:activity-compose:1.10.1")
    implementation("androidx.compose.material3:material3")
    implementation("androidx.compose.material:material-icons-extended")
    implementation("androidx.compose.foundation:foundation")
    implementation("androidx.lifecycle:lifecycle-viewmodel-compose:2.9.0")
    implementation("androidx.lifecycle:lifecycle-runtime-compose:2.9.0")
    implementation("androidx.work:work-runtime-ktx:2.10.1")
    implementation("io.coil-kt:coil-compose:2.7.0")
    implementation("io.coil-kt:coil-svg:2.7.0")
    implementation("androidx.exifinterface:exifinterface:1.3.7")
    implementation("com.squareup.okhttp3:okhttp:4.12.0")
    implementation("org.osmdroid:osmdroid-android:6.1.20")
    implementation("com.amap.api:3dmap-location-search:11.3.300_loc11.3.300_sea9.8.1")
    androidTestImplementation("androidx.test:runner:1.6.2")
    androidTestImplementation("androidx.test.ext:junit:1.2.1")
    testImplementation("junit:junit:4.13.2")
    testImplementation("org.json:json:20240303")
    testImplementation("com.squareup.okhttp3:mockwebserver:4.12.0")
}
