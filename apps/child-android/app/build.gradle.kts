import com.android.build.api.variant.BuildConfigField

plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    id("kotlin-kapt")
    id("com.google.dagger.hilt.android")
    id("com.google.devtools.ksp")
}

/**
 * Roadmap 1.5 (#319): the Google Services plugin turns `app/google-services.json` into the resource
 * values FirebaseApp reads at startup, so without it `FirebaseMessagingService.onNewToken` never runs
 * and the agent never holds a token to publish.
 *
 * Applied conditionally, and outside the `plugins` block, because the plugin fails configuration with
 * `File google-services.json is missing` when that file is absent — and it is absent on CI and in every
 * fresh clone: it carries a Firebase project id and API key, so it is gitignored, never committed. The
 * FCM-free build (poll fallback, §14.2) is the default and must stay buildable; a machine that has the
 * file gets real FCM. The unconditional form is measured in the PR: it fails the build here.
 */
if (file("google-services.json").exists()) {
    apply(plugin = "com.google.gms.google-services")
}

// Plan 1.8: a real release signing config, read from the environment so no key material ever sits in
// the repo. When the four variables are absent (CI, a tester's machine) the release build falls back
// to the debug key and says so — the APK still installs, it is just not the store key.
val releaseKeystore = System.getenv("OSRA_UPLOAD_KEYSTORE")
val releaseKeystorePassword = System.getenv("OSRA_UPLOAD_KEYSTORE_PASSWORD")
val releaseKeyAlias = System.getenv("OSRA_UPLOAD_KEY_ALIAS")
val releaseKeyPassword = System.getenv("OSRA_UPLOAD_KEY_PASSWORD")
// #412 review: `file()` resolves against the APP module, not the project root, so `OSRA_UPLOAD_KEYSTORE=app/upload.jks`
// (what the CI job exports) was looked up as `app/app/upload.jks` and never found — every "signed" release was
// debug-signed. `rootProject.file()` is what the parent app uses and what the CI path means.
val releaseKeystoreFile = releaseKeystore?.let { rootProject.file(it) }
val hasReleaseKey = !releaseKeystore.isNullOrBlank() && !releaseKeystorePassword.isNullOrBlank() &&
    !releaseKeyAlias.isNullOrBlank() && !releaseKeyPassword.isNullOrBlank() &&
    releaseKeystoreFile != null && releaseKeystoreFile.exists()

// ADR-0039 D2: the Full build has its **own** signing key, kept apart from the Play upload key so losing or
// rotating one never touches the other. Same four-variable shape as the upload key, and the same loud failure
// when it is half configured. Play must never read these: only the `full` flavour uses this config.
val fullKeystore = System.getenv("OSRA_FULL_KEYSTORE")
val fullKeystorePassword = System.getenv("OSRA_FULL_KEYSTORE_PASSWORD")
val fullKeyAlias = System.getenv("OSRA_FULL_KEY_ALIAS")
val fullKeyPassword = System.getenv("OSRA_FULL_KEY_PASSWORD")
val fullKeystoreFile = fullKeystore?.let { rootProject.file(it) }
val hasFullKey = !fullKeystore.isNullOrBlank() && !fullKeystorePassword.isNullOrBlank() &&
    !fullKeyAlias.isNullOrBlank() && !fullKeyPassword.isNullOrBlank() &&
    fullKeystoreFile != null && fullKeystoreFile.exists()
val anyFullEnv = listOf(fullKeystore, fullKeystorePassword, fullKeyAlias, fullKeyPassword).any { !it.isNullOrBlank() }
if (anyFullEnv && !hasFullKey) {
    val missing = mutableListOf<String>()
    if (fullKeystore.isNullOrBlank()) missing.add("OSRA_FULL_KEYSTORE")
    if (fullKeystorePassword.isNullOrBlank()) missing.add("OSRA_FULL_KEYSTORE_PASSWORD")
    if (fullKeyAlias.isNullOrBlank()) missing.add("OSRA_FULL_KEY_ALIAS")
    if (fullKeyPassword.isNullOrBlank()) missing.add("OSRA_FULL_KEY_PASSWORD")
    if (missing.isEmpty()) missing.add("a keystore file at ${fullKeystoreFile?.absolutePath ?: "?"} (not found)")
    throw GradleException("Full signing is half configured; missing or unusable: ${missing.joinToString()}")
}

val ciTestKeystore = System.getenv("OSRA_CI_TEST_KEYSTORE")
val ciTestKeystorePassword = System.getenv("OSRA_CI_TEST_KEYSTORE_PASSWORD")
val ciTestKeyAlias = System.getenv("OSRA_CI_TEST_KEY_ALIAS")
val ciTestKeyPassword = System.getenv("OSRA_CI_TEST_KEY_PASSWORD")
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

// #409 / #408's sibling: a **signed** release must not ship without Firebase config. Without the file the
// Google Services plugin above is not applied, so there are no `google_app_id`/`gcm_defaultSenderId`
// resources, `getToken()` returns nothing and no push token can register - silently, with no error. The
// debug artefacts are allowed to build config-less on purpose (#317); only the upload path is refused.
// A half-configured release is a mistake, not a choice: name what is missing rather than silently
// falling back to the debug key, which is how the keystore-path bug above stayed invisible.
val anyReleaseEnv = listOf(releaseKeystore, releaseKeystorePassword, releaseKeyAlias, releaseKeyPassword)
    .any { !it.isNullOrBlank() }
if (anyReleaseEnv && !hasReleaseKey) {
    val missing = mutableListOf<String>()
    if (releaseKeystore.isNullOrBlank()) missing.add("OSRA_UPLOAD_KEYSTORE")
    if (releaseKeystorePassword.isNullOrBlank()) missing.add("OSRA_UPLOAD_KEYSTORE_PASSWORD")
    if (releaseKeyAlias.isNullOrBlank()) missing.add("OSRA_UPLOAD_KEY_ALIAS")
    if (releaseKeyPassword.isNullOrBlank()) missing.add("OSRA_UPLOAD_KEY_PASSWORD")
    // All four set but the flag is still false: the file is the problem, so name the resolved path.
    if (missing.isEmpty()) missing.add("a keystore file at ${releaseKeystoreFile?.absolutePath ?: "?"} (not found)")
    throw GradleException("release signing is half configured; missing or unusable: ${missing.joinToString()}")
}

// #409 / #1217: a **signed** release (Play OR Full) must not ship without Firebase config — no
// `google_app_id`/`gcm_defaultSenderId`, so `getToken()` returns nothing and commands fall back to
// 60 s polling silently. Debug variants stay config-less by design (#317).
if ((hasReleaseKey || hasFullKey) && !file("google-services.json").exists()) {
    throw GradleException(
        "google-services.json is missing for a signed release build (a release or Full keystore is configured). " +
            "Add app/google-services.json (the child agent's layout), or build a debug variant.",
    )
}

// These are public verification keys. The staging release URL and trust root are
// compiled exclusively into staging Full builds. An ordinary build has no update feed.
val updateChannel = System.getenv("OSRA_FULL_UPDATE_CHANNEL").orEmpty()
require(updateChannel in setOf("", "production", "staging")) { "Invalid OSRA_FULL_UPDATE_CHANNEL" }

android {
    namespace = "com.familyshield.agent"
    // #1638: the JVM suite now drives Android edges with Mockito (#1066 review), and a stubbed
    // android.jar throws on every Log call, which made any test of a logging path impossible. Returning
    // defaults is the standard AGP setting for this; it changes no device behaviour.
    testOptions {
        unitTests.isIncludeAndroidResources = true // the real WorkManager reads its settings from resources
        unitTests.isReturnDefaultValues = true
    }
    // targetSdk 36: Play refuses new apps and updates below it since 31 Aug 2026
    // (developer.android.com/google/play/requirements/target-sdk). API 36 needs AGP 8.9.1 or newer.
    compileSdk = 36
    buildToolsVersion = "36.0.0"
    defaultConfig {
        // Play identity, decided by Karim on 2026-10-29 (decision 2B): this is what an installed app
        // reports, and Play freezes it forever once anything is uploaded — internal testing included.
        // Deliberately *only* the applicationId: `namespace` and the Kotlin package stay
        // `com.familyshield.agent`, so hundreds of source files, proguard's class-name keeps and the
        // manifest component names are untouched. `EssentialPackages.OWN_PACKAGE` derives from this
        // value, so the agent cannot stop recognising itself.
        applicationId = "com.osratech.child"
        minSdk = 26
        targetSdk = 36
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
        // Play refuses a second upload under a versionCode it already has, so the number must rise with every
        // published build. CI sets `OSRA_VERSION_CODE` from its own run number, which only ever increases; the
        // literal below is the floor for a local build and the value a tester's APK reports.
        val osraVersionCode = (System.getenv("OSRA_VERSION_CODE") ?: "2").trim().toIntOrNull() ?: 2
        versionCode = maxOf(osraVersionCode, 2)
        versionName = (System.getenv("OSRA_VERSION_NAME") ?: "0.2.0").trim().ifBlank { "0.2.0" }
        // G4 of the customer guide. Declared here so every variant has the field; the real value is set on
        // `release` only (below), because a debug APK is what a tester points at a LAN server.
        buildConfigField("String", "API_BASE", "\"\"")
        // #1305 item 7 / ADR-0053: 3-before / 3-after flagged message context stays OFF by default.
        // Debug builds may opt in via OSRA_SOCIAL_MESSAGE_CONTEXT=true / -Posra.socialMessageContext=true;
        // release builds below hard-pin false unless API_BASE explicitly targets staging.
        buildConfigField("boolean", "SOCIAL_MESSAGE_CONTEXT_ENABLED", "false")
        // Animated permission guides (Karim 4 Dec 2026): OFF everywhere except Full debug and the Full
        // staging channel (test families). The Play build has no guide activity at all.
        buildConfigField("boolean", "PERMISSION_GUIDE_ENABLED", "false")
        buildConfigField("boolean", "STAGING_UPDATE_ROUTING", "false")
        // #741 / osra-security#161: build-time switch for the API 34 shade collapse fallback.
        // Release builds hard-pin false below; debug builds default to true and may opt out at
        // build time via OSRA_SHADE_HOME_FALLBACK=false or -Posra.shadeHomeFallback=false so CI
        // can report switched-off behavior alongside the switched-on run.
        buildConfigField("boolean", "SHADE_HOME_FALLBACK_ENABLED", "false")
    }
    signingConfigs {
        // ADR-0039 D2: `fullRelease` reads only the OSRA_FULL_* variables, so the Play upload key is never
        // used for a Full artefact and the Full key is never used for a store build.
        create("fullRelease") {
            if (hasFullKey) {
                storeFile = fullKeystoreFile
                storePassword = fullKeystorePassword
                keyAlias = fullKeyAlias
                keyPassword = fullKeyPassword
            }
        }
        create("release") {
            if (hasReleaseKey) {
                storeFile = releaseKeystoreFile
                storePassword = releaseKeystorePassword
                keyAlias = releaseKeyAlias
                keyPassword = releaseKeyPassword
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
    buildFeatures {
        compose = true
        // ADR-0016 §4: the onboarding row that names notification capture must exist only in Full.
        buildConfig = true
    }
    composeOptions { kotlinCompilerExtensionVersion = "1.5.14" }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    kotlinOptions { jvmTarget = "17" }
    // #1148 (Karim's rule): fail Android Lint on any hardcoded user-visible XML string (run in CI for Play + Full).
    lint {
        checkOnly += "HardcodedText"
        error += "HardcodedText"
        abortOnError = true
    }
    buildTypes {
        release {
            // Plan 1.8: shrunk and obfuscated; the keep rules in proguard-rules.pro cover Moshi's
            // reflective DTOs, Retrofit, Room, Hilt and the OS-instantiated components.
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
            // ADR-0039 D2: the signing key is chosen per FLAVOUR, below, not here. A `signingConfig` on the
            // build type wins over the flavour's in AGP, so setting one here silently gave Full the store's
            // key (or the debug key) while the flavour block looked correct — caught by Claude on #659 in the
            // `signingReport`, and proved there: with OSRA_FULL_* set, `fullRelease` still resolved to debug.
            // Release never sets `signingConfig` on a build type; the flavours own it. Only debug has
            // the #1418 CI-test override, which does not read either release key.
            // G4 of the customer guide: the server a store build pairs against, so it never asks a child to
            // type an address the parent's screen cannot show. Read from the same repository variable the
            // parent app uses (`OSRA_API_BASE`), or `-Posra.apiBase=` locally. Checked here rather than only
            // in CI, so a quoted or cleartext value cannot reach the generated source at all; `debug` keeps
            // the empty default, because a debug APK is what a tester points at a LAN server.
            val pairApiBase = (System.getenv("OSRA_API_BASE") ?: project.findProperty("osra.apiBase") ?: "")
                .toString().trim()
            if (pairApiBase.isNotEmpty() && !pairApiBase.startsWith("https://")) {
                throw GradleException(
                    "OSRA_API_BASE must start with https:// (got '$pairApiBase'): a release bundle refuses " +
                        "cleartext, so a pairing address that is not https cannot work.",
                )
            }
            // A URL is letters, digits and a short punctuation set. Anything else — a quote, a
            // backslash, a space — would break the generated Java source, so it fails here instead.
            if (pairApiBase.isNotEmpty() && Regex("[^A-Za-z0-9:/._~-]").containsMatchIn(pairApiBase)) {
                throw GradleException("OSRA_API_BASE may only contain letters, digits and :/._~- (got '$pairApiBase')")
            }
            val requiredUpdateApiBase = when (updateChannel) {
                "staging" -> "https://api.staging.osratech.com"
                "production" -> "https://api.osratech.com"
                else -> null
            }
            if (requiredUpdateApiBase != null && pairApiBase.removeSuffix("/") != requiredUpdateApiBase) {
                throw GradleException("The $updateChannel Full update channel requires OSRA_API_BASE=$requiredUpdateApiBase")
            }
            buildConfigField("String", "API_BASE", "\"$pairApiBase\"")
            // #1305 item 7 / ADR-0053 (Ahmed #1325 note): a production release APK cannot enable
            // message context even if OSRA_SOCIAL_MESSAGE_CONTEXT=true is set in the environment.
            val socialContextRequested = (
                System.getenv("OSRA_SOCIAL_MESSAGE_CONTEXT")
                    ?: project.findProperty("osra.socialMessageContext")
                    ?: "false"
                ).toString().trim().equals("true", ignoreCase = true)
            val isStagingApiBase = pairApiBase.contains("staging", ignoreCase = true)
            buildConfigField(
                "boolean",
                "SOCIAL_MESSAGE_CONTEXT_ENABLED",
                (socialContextRequested && isStagingApiBase).toString(),
            )
            // #741 / osra-security#161: release builds always keep the fallback off regardless of env/property.
            buildConfigField("boolean", "SHADE_HOME_FALLBACK_ENABLED", "false")
        }
        debug {
            signingConfig = if (hasCiTestKey) signingConfigs.getByName("ciTest") else signingConfigs.getByName("debug")
            // The debug build keeps cleartext (LAN / 10.0.2.2 dev servers) via src/debug/res/xml/network_security_config.xml.
            val socialContextDebug = (
                System.getenv("OSRA_SOCIAL_MESSAGE_CONTEXT")
                    ?: project.findProperty("osra.socialMessageContext")
                    ?: "false"
                ).toString().trim().equals("true", ignoreCase = true)
            buildConfigField("boolean", "SOCIAL_MESSAGE_CONTEXT_ENABLED", socialContextDebug.toString())
            val shadeHomeFallbackDebug = (
                System.getenv("OSRA_SHADE_HOME_FALLBACK")
                    ?: project.findProperty("osra.shadeHomeFallback")
                    ?: "true"
                ).toString().trim().equals("true", ignoreCase = true)
            buildConfigField("boolean", "SHADE_HOME_FALLBACK_ENABLED", shadeHomeFallbackDebug.toString())
        }
    }
    /**
     * ADR-0016: two distribution builds. `play` declares neither the notification listener nor
     * BIND_NOTIFICATION_LISTENER_SERVICE, so the store artefact cannot read notifications at all;
     * `full` adds `src/full/AndroidManifest.xml` and the listener service. Variant names are spelled
     * out at every call site (CI, the signing script, the docs) — no aliases, so a missing variant is
     * a build error rather than a silently different artefact.
     */
    flavorDimensions += "distribution"
    productFlavors {
        create("play") {
            dimension = "distribution"
            // ADR-0039 D2: the store build signs with the upload key. A missing key falls back to debug **with
            // a warning naming the right variables**, so a tester's sideload still installs while nobody
            // mistakes it for a release.
            signingConfig = if (hasReleaseKey) {
                signingConfigs.getByName("release")
            } else {
                logger.warn("OSRA: no upload keystore in the environment (OSRA_UPLOAD_KEYSTORE / _PASSWORD / OSRA_UPLOAD_KEY_ALIAS / OSRA_UPLOAD_KEY_PASSWORD) — Play release APK is debug-signed")
                signingConfigs.getByName("debug")
            }
            // No NotificationListenerService and no BIND_NOTIFICATION_LISTENER_SERVICE in this artefact,
            // so onboarding must not ask for a permission the build cannot use (ADR-0016 §4).
            buildConfigField("boolean", "CAPTURE_NOTIFICATIONS", "false")
            // ADR-0021: no READ_CALL_LOG / READ_SMS in this artefact, so the observer must not register.
            buildConfigField("boolean", "CAPTURE_CALL_SMS", "false")
        }
        create("full") {
            dimension = "distribution"
            buildConfigField("boolean", "CAPTURE_NOTIFICATIONS", "true")
            buildConfigField("boolean", "CAPTURE_CALL_SMS", "true")
            // ADR-0039 D1: the Full build is its own app, so a phone can tell it from the Play one, Play can
            // never be handed a Full artefact, and the two can carry different signing keys. `namespace` and the
            // Kotlin packages are untouched, and `EssentialPackages.OWN_PACKAGE` derives from
            // `BuildConfig.APPLICATION_ID`, so the agent still recognises itself.
            applicationIdSuffix = ".full"
            versionNameSuffix = "-full"
            // ADR-0039 D2: the Full key, and only the Full key. `buildTypes.release` cannot see the flavour, so
            // the choice is made here rather than in a variant hook that AGP 8 makes read-only.
            signingConfig = if (hasFullKey) {
                signingConfigs.getByName("fullRelease")
            } else {
                logger.warn("OSRA: no Full keystore in the environment (OSRA_FULL_KEYSTORE / _PASSWORD / OSRA_FULL_KEY_ALIAS / OSRA_FULL_KEY_PASSWORD) — Full release APK is debug-signed")
                signingConfigs.getByName("debug")
            }
        }
    }
}

androidComponents {
    onVariants(selector().withFlavor("distribution" to "full")) { variant ->
        val channel = if (variant.buildType == "release") updateChannel else ""
        fun field(name: String, value: String) {
            variant.buildConfigFields.put(name, BuildConfigField("String", "\"$value\"", null))
        }
        fun setting(expectedChannel: String, suffix: String, pattern: Regex) {
            val name = "FULL_UPDATE_$suffix"
            val value = if (channel == expectedChannel) {
                System.getenv("OSRA_$name").orEmpty().also {
                    require(pattern.matches(it)) { "Missing or malformed OSRA_$name for the $channel Full update channel" }
                }
            } else ""
            field(name, value)
        }

        val manifestKey = Regex("[0-9A-Fa-f]{64}")
        field("FULL_UPDATE_CHANNEL", channel)
        variant.buildConfigFields.put(
            "STAGING_UPDATE_ROUTING",
            BuildConfigField("boolean", (channel == "staging").toString(), null),
        )
        variant.buildConfigFields.put(
            "PERMISSION_GUIDE_ENABLED",
            BuildConfigField("boolean", (channel == "staging" || variant.buildType == "debug").toString(), null),
        )
        setting("production", "M1", manifestKey)
        setting("production", "M2", manifestKey)
        setting("staging", "STAGING_KEY", manifestKey)
        setting("staging", "STAGING_KEY_ID", Regex("s[0-9]+"))
        setting(
            "staging",
            "STAGING_RELEASE",
            Regex("https://github[.]com/handfulofluck-lab/osra/releases/download/staging-child-latest"),
        )
        setting("staging", "STAGING_ASSET_HOST", Regex("release-assets[.]githubusercontent[.]com"))
        field("FULL_UPDATE_STAGING_TEST_APK", if (channel == "staging") {
            "https://github.com/handfulofluck-lab/osra/releases/download/staging-child-test/osra-child-full-staging-test.apk"
        } else "")
    }
}

kapt {
    // Required by Hilt: rewrites error types (e.g. @error.NonExistentClass stubs) during kapt.
    correctErrorTypes = true
}

/**
 * ADR-0021's merged-manifest gate (`PlayMergedManifestTest`, `FullMergedManifestTest`) reads the
 * manifest AGP produced after merging, `app/build/intermediates/merged_manifests/<flavor><BuildType>/…`.
 * `process<Flavor><BuildType>Manifest` is what writes it, and the unit-test task does not otherwise
 * depend on it — so without the wiring below the gate would skip on a clean build (which is how the hole
 * it closes stayed invisible). Both flavours and both build types are merged for either test task because
 * each gate class reads its own artefacts, and a missing artefact is then a real failure instead of a
 * routine skip. Issue #170 uses the release half: `android:testOnly` must be present in the debug merge
 * and absent from the release merge, so the release manifest has to be built by the same task that runs
 * the assertion.
 */
tasks.withType<org.gradle.api.tasks.testing.Test>().configureEach {
    val variant = Regex("""^test(Play|Full)(Debug)UnitTest$""").matchEntire(name) ?: return@configureEach
    // MergedManifestLocator documents `-Dosra.mergedManifest.<variant>=<path>` for pointing the gate at a
    // manifest explicitly, but Gradle does not pass arbitrary CLI `-D` properties to the test worker.
    // Forward the `osra.*` ones so that documented override (and the doctored-input check) works.
    System.getProperties().forEach { key, value ->
        val property = key.toString()
        if (property.startsWith("osra.")) systemProperty(property, value.toString())
        // A replacement at the same override path must invalidate the previous result too.
        if (property.startsWith("osra.mergedManifest.") && value.toString().isNotBlank()) {
            inputs.files(file(value.toString())).withPathSensitivity(PathSensitivity.RELATIVE)
        }
    }
    // #753: task ordering alone does not invalidate a cached test. The locator reads all four
    // merges, even on a single-flavour run. Track only the XML under those variant directories.
    for (flavor in listOf("Play", "Full")) {
        for (buildType in listOf(variant.groupValues[2], "Release")) {
            dependsOn("process$flavor${buildType}Manifest")
            val merged = "intermediates/merged_manifests/${flavor.lowercase()}$buildType"
            inputs.files(layout.buildDirectory.dir(merged).map { dir ->
                dir.asFileTree.matching { include("**/AndroidManifest.xml") }
            }).withPathSensitivity(PathSensitivity.RELATIVE)
        }
    }
    // Gradle compares content, so a timestamp-only edit of a source manifest needs a separate input.
    val manifests = fileTree("src") { include("*/AndroidManifest.xml") }
    inputs.files(manifests).withPathSensitivity(PathSensitivity.RELATIVE)
    inputs.property("sourceManifestTimes", providers.provider {
        manifests.files.associate { it.parentFile.name to it.lastModified() }
    })
}

dependencies {
    implementation("androidx.core:core-ktx:1.13.1")
    implementation("androidx.lifecycle:lifecycle-runtime-ktx:2.8.0")
    implementation("androidx.lifecycle:lifecycle-service:2.8.0")
    implementation("com.google.dagger:hilt-android:2.51.1")
    kapt("com.google.dagger:hilt-compiler:2.51.1")
    implementation("com.squareup.retrofit2:retrofit:2.11.0")
    implementation("com.squareup.retrofit2:converter-moshi:2.11.0")
    implementation("com.squareup.moshi:moshi-kotlin:1.15.1")
    implementation("com.squareup.okhttp3:logging-interceptor:4.12.0")
    implementation("com.google.android.gms:play-services-location:21.2.0")
    implementation("com.google.firebase:firebase-messaging-ktx:24.0.0")
    implementation("androidx.work:work-runtime-ktx:2.9.0")
    // #741: not below 1.1.3. Older versions throw when the first write creates the file during a read
    // (SettingsFirstWriteRace741Test), and the app then crashes at its first start.
    implementation("androidx.datastore:datastore-preferences:1.1.3")
    implementation("androidx.security:security-crypto:1.1.0-alpha06")
    "fullImplementation"("com.google.crypto.tink:tink-android:1.8.0")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.7.3")

    // Roadmap 3.2: QR pairing. CameraX is Apache-2.0. The ML Kit barcode model is bundled (its
    // licence is Google's ML Kit terms, not Apache-2.0) so the first scan works offline — the
    // five-minute first-run test must not wait for a model download. Size is measured in the PR.
    implementation("androidx.camera:camera-core:1.3.4")
    implementation("androidx.camera:camera-camera2:1.3.4")
    implementation("androidx.camera:camera-lifecycle:1.3.4")
    implementation("androidx.camera:camera-view:1.3.4")
    implementation("com.google.mlkit:barcode-scanning:17.3.0")

    // Room (ksp compiler)
    implementation("androidx.room:room-runtime:2.6.1")
    implementation("androidx.room:room-ktx:2.6.1")
    ksp("androidx.room:room-compiler:2.6.1")

    // Compose (BOM + activity-compose + material3) for BlockActivity/LockActivity
    implementation(platform("androidx.compose:compose-bom:2024.05.00"))
    implementation("androidx.compose.ui:ui")
    implementation("androidx.compose.material3:material3")
    implementation("androidx.compose.ui:ui-tooling-preview")
    debugImplementation("androidx.compose.ui:ui-tooling")
    implementation("androidx.activity:activity-compose:1.9.0")

    testImplementation("junit:junit:4.13.2")
    testImplementation("org.mockito:mockito-core:5.14.2")
    testImplementation("com.squareup.okhttp3:mockwebserver:4.12.0")
    // Runs the pairing, PIN and settings code on real Android classes. Tests only; not in any build.
    testImplementation("org.robolectric:robolectric:4.13")

    // #741: on-emulator child-escape instrumentation tests (PIN gate + Ring). Kept strictly under
    // androidTestImplementation so the app's Play/Full merged manifests (ADR-0021) stay untouched.
    androidTestImplementation("androidx.test:runner:1.6.2")
    androidTestImplementation("androidx.test:rules:1.6.1")
    androidTestImplementation("androidx.test:core-ktx:1.6.1")
    androidTestImplementation("androidx.test.ext:junit:1.2.1")
    androidTestImplementation("androidx.test.uiautomator:uiautomator:2.3.0")
}

// Robolectric's Android runtime comes through Gradle like every other dependency, so the tests download nothing.
val robolectricAndroid: Configuration by configurations.creating
dependencies { robolectricAndroid("org.robolectric:android-all-instrumented:14-robolectric-10818077-i6") }
val copyRobolectricAndroid by tasks.registering(Copy::class) {
    from(robolectricAndroid)
    into(layout.buildDirectory.dir("robolectric-android"))
}
tasks.withType<Test>().configureEach {
    dependsOn(copyRobolectricAndroid)
    systemProperty("robolectric.offline", "true")
    systemProperty("robolectric.dependency.dir", layout.buildDirectory.dir("robolectric-android").get().asFile.absolutePath)
}

// #440 review: PairingStringsTest and ResetCodeStringsTest read src/main/res/values*/strings.xml from
// disk, so the resource files were not inputs of the test task and an edited translation left it
// UP-TO-DATE locally. Declaring the directory makes Gradle rerun the tests when a string changes.
// #1538 review: ReflectiveMoshiKeepRulesTest reads proguard-rules.pro and every flavour's sources from
// disk, so an edited keep rule (or a new adapter in another flavour) must rerun it, not leave it UP-TO-DATE.
tasks.withType<Test>().configureEach {
    inputs.dir("src/main/res").withPathSensitivity(PathSensitivity.RELATIVE)
    if (file("src/main/resources").isDirectory) {
        inputs.dir("src/main/resources").withPathSensitivity(PathSensitivity.RELATIVE)
    }
    inputs.file("proguard-rules.pro").withPathSensitivity(PathSensitivity.RELATIVE)
    listOf("main", "full", "play", "debug", "release").map { "src/$it/java" }.map { file(it) }.filter { it.isDirectory }.forEach {
        inputs.dir(it).withPathSensitivity(PathSensitivity.RELATIVE)
    }
}
