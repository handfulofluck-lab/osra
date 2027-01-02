import java.util.Base64
import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Secrets and signing material come from android/local.properties (gitignored) or the environment.
// Nothing here is committed; CI injects them from repository secrets (docs/test-guides/PUBLISHING-READINESS.md).
val localProps = Properties().apply {
    val f = rootProject.file("local.properties")
    if (f.exists()) f.inputStream().use { load(it) }
}
fun secret(name: String): String? = (localProps.getProperty(name) ?: System.getenv(name))?.takeIf { it.isNotBlank() }
val mapsApiKey = secret("MAPS_API_KEY") ?: ""
val releaseStoreFile = secret("OSRA_UPLOAD_KEYSTORE")
val ciTestKeystore = secret("OSRA_CI_TEST_KEYSTORE")
val ciTestKeystorePassword = secret("OSRA_CI_TEST_KEYSTORE_PASSWORD")
val ciTestKeyAlias = secret("OSRA_CI_TEST_KEY_ALIAS")
val ciTestKeyPassword = secret("OSRA_CI_TEST_KEY_PASSWORD")
val ciTestKeystoreFile = ciTestKeystore?.let { rootProject.file(it) }
val hasCiTestKey = !ciTestKeystore.isNullOrBlank() && !ciTestKeystorePassword.isNullOrBlank() &&
    !ciTestKeyAlias.isNullOrBlank() && !ciTestKeyPassword.isNullOrBlank() &&
    ciTestKeystoreFile != null && ciTestKeystoreFile.exists()
val anyCiTestEnv = listOf(ciTestKeystore, ciTestKeystorePassword, ciTestKeyAlias, ciTestKeyPassword)
    .any { !it.isNullOrBlank() }
if (anyCiTestEnv && !hasCiTestKey) {
    val missing = mutableListOf<String>()
    if (ciTestKeystore.isNullOrBlank()) missing.add("OSRA_CI_TEST_KEYSTORE")
    if (ciTestKeystorePassword.isNullOrBlank()) missing.add("OSRA_CI_TEST_KEYSTORE_PASSWORD")
    if (ciTestKeyAlias.isNullOrBlank()) missing.add("OSRA_CI_TEST_KEY_ALIAS")
    if (ciTestKeyPassword.isNullOrBlank()) missing.add("OSRA_CI_TEST_KEY_PASSWORD")
    if (missing.isEmpty()) missing.add("a keystore file at ${ciTestKeystoreFile?.absolutePath ?: "?"} (not found)")
    throw GradleException("CI test signing is half configured; missing or unusable: ${missing.joinToString()}")
}

// Flutter hands its --dart-define values over as a comma-separated list of base64 "NAME=value" entries.
val dartDefines = (findProperty("dart-defines") as String?).orEmpty().split(",")
    .filter { it.isNotBlank() }
    .map { String(Base64.getDecoder().decode(it)) }

// The Family plan screen takes real money (lib/features/plan/family_plan.dart). Only production may confirm it: a
// purchase that another server hears of gives the family nothing, and Google refunds it after three days. So a
// store build with the plan on needs the live address and no second one beside it. A test build may use another server:
// the free days and the pause are tried out on the test server first.
if (releaseStoreFile != null && dartDefines.any { it.startsWith("OSRA_PLAN=") && it != "OSRA_PLAN=false" }) {
    val addresses = dartDefines.filter { it.startsWith("API_BASE=") }
    if (addresses != listOf("API_BASE=https://api.osratech.com")) {
        // The rejected value is not printed: these lines end up in build logs.
        throw GradleException(
            "OSRA_PLAN needs the production server: exactly one --dart-define=API_BASE=https://api.osratech.com " +
                "(this build gives ${addresses.size}).",
        )
    }
}

// The signed privacy text names Google Maps only. A build signed with the upload key therefore needs Google's
// map key, and may not carry the OpenStreetMap switch of the test builds (lib/features/map/map_engine.dart).
if (releaseStoreFile != null) {
    if (dartDefines.any { it.startsWith("OSRA_TEST_OSM_MAPS=") && it != "OSRA_TEST_OSM_MAPS=false" }) {
        throw GradleException(
            "OSRA_TEST_OSM_MAPS is for test builds only; this is a store build (OSRA_UPLOAD_KEYSTORE is set).",
        )
    }
    // "Install anyway" help for OSRA Kids Full (lib/widgets/play_protect_update_card.dart). Our own staging APK is
    // signed through the same OSRA_UPLOAD_KEYSTORE with the lab key and may carry it, so only an APK build passes.
    val onlyApks = gradle.startParameter.taskNames
        .let { tasks -> tasks.isNotEmpty() && tasks.all { it.substringAfterLast(':').startsWith("assemble") } }
    if (!onlyApks && dartDefines.any { it.startsWith("OSRA_FULL_CHILD_HELP=") && it != "OSRA_FULL_CHILD_HELP=false" }) {
        throw GradleException(
            "OSRA_FULL_CHILD_HELP is for test APKs only; this is a store build (OSRA_UPLOAD_KEYSTORE is set).",
        )
    }
    if (mapsApiKey.isBlank() || "MAPS_API_KEY_CONFIGURED=true" !in dartDefines) {
        throw GradleException(
            "A store build (OSRA_UPLOAD_KEYSTORE is set) needs Google's map: set MAPS_API_KEY and pass " +
                "--dart-define=MAPS_API_KEY_CONFIGURED=true.",
        )
    }
}

// #400 / #317: Firebase config is never committed. Without google-services.json the plugin must not be
// applied — applying it unconditionally makes `:app:processDebugGoogleServices` fail the build — so the
// build stays green and push is simply absent, which is what `FcmPushTokenSource` reports.
if (file("google-services.json").exists()) {
    apply(plugin = "com.google.gms.google-services")
} else if (releaseStoreFile != null) {
    // A signed release without Firebase config would ship with no push token at all, silently — the
    // false-green pattern from #361 applied to push (#400). CI without the upload keystore keeps the
    // debug key and is allowed to build; anything that produces an uploadable artefact is not.
    throw GradleException(
        "google-services.json is missing for a signed release build (OSRA_UPLOAD_KEYSTORE is set). " +
            "Add android/app/google-services.json, or unset OSRA_UPLOAD_KEYSTORE for a config-less build.",
    )
}

android {
    namespace = "dev.familyshield.familyshield_parent"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
        // `flutter_local_notifications` 21 uses java.time, which needs the desugared
        // library on minSdk < 26. Without this the release build fails at
        // `:app:checkReleaseAarMetadata` with "requires core library desugaring" —
        // and `flutter test` never builds the bundle, so the suite cannot catch it
        // (#395 review).
        isCoreLibraryDesugaringEnabled = true
    }

    defaultConfig {
        // Play identity, decided by Karim on 2026-10-29 (decision 2B). See the child agent's
        // build.gradle.kts for the reasoning: applicationId only, the Dart/Kotlin package names stay.
        applicationId = "com.osratech.osraparent"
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
        manifestPlaceholders["MAPS_API_KEY"] = mapsApiKey
    }

    signingConfigs {
        if (releaseStoreFile != null) {
            create("upload") {
                storeFile = rootProject.file(releaseStoreFile)
                storePassword = secret("OSRA_UPLOAD_KEYSTORE_PASSWORD")
                keyAlias = secret("OSRA_UPLOAD_KEY_ALIAS") ?: "upload"
                keyPassword = secret("OSRA_UPLOAD_KEY_PASSWORD")
            }
        }
        create("ciTest") {
            if (hasCiTestKey) {
                storeFile = ciTestKeystoreFile
                storePassword = ciTestKeystorePassword
                keyAlias = ciTestKeyAlias
                keyPassword = ciTestKeyPassword
            }
        }
    }

    buildTypes {
        release {
            // Real upload key when OSRA_UPLOAD_KEYSTORE is configured; debug key otherwise so
            // `flutter run --release` keeps working on a dev box. CI fails the release job if the
            // upload key is missing (see .github/workflows/ci.yml).
            signingConfig = if (releaseStoreFile != null) signingConfigs.getByName("upload") else signingConfigs.getByName("debug")
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
        }
        debug {
            signingConfig = if (hasCiTestKey) signingConfigs.getByName("ciTest") else signingConfigs.getByName("debug")
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

dependencies {
    // Pairs with isCoreLibraryDesugaringEnabled above (#395 review).
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")
}

flutter {
    source = "../.."
}
