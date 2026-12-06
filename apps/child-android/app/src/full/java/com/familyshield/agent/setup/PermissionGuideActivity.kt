package com.familyshield.agent.setup

import android.annotation.SuppressLint
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.util.Log
import android.webkit.JavascriptInterface
import android.webkit.RenderProcessGoneDetail
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.activity.ComponentActivity

/**
 * Plays the offline permission-guide animation (assets/permission_guide/guide.html, Full flavour only)
 * and returns. It never decides anything: Continue, Skip, "no guide for this phone", Back, or a missing
 * WebView all just finish, and [PairingActivity] then opens the permission screen as it always did.
 *
 * The page is a bundled asset with no network references; network loads are blocked and navigation
 * away from the asset is refused. Only Build values and ROM version properties are passed in, no
 * personal data. Not exported.
 */
class PermissionGuideActivity : ComponentActivity() {
    private var web: WebView? = null
    private var grant: String? = null

    @SuppressLint("SetJavaScriptEnabled")
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val grant = intent.getStringExtra(PermissionGuideGate.EXTRA_GRANT)
        val substep = intent.getStringExtra(PermissionGuideGate.EXTRA_SUBSTEP)?.takeIf { it.isNotBlank() }
        this.grant = grant
        if (grant.isNullOrBlank()) return done()
        val view = try {
            WebView(this)
        } catch (t: Throwable) {
            // No Android System WebView on this phone: skip straight to the permission screen.
            Log.w(TAG, "WebView unavailable, skipping guide", t)
            return done()
        }
        web = view
        view.settings.javaScriptEnabled = true // bundled asset only
        view.settings.allowContentAccess = false
        view.settings.allowFileAccess = false // file:///android_asset stays readable regardless
        view.settings.blockNetworkLoads = true
        view.webViewClient = object : WebViewClient() {
            override fun shouldOverrideUrlLoading(v: WebView, r: WebResourceRequest): Boolean = true

            // The page failed to load: go straight to the permission screen.
            override fun onReceivedError(v: WebView, r: WebResourceRequest, e: WebResourceError) {
                if (r.isForMainFrame) {
                    Log.w(TAG, "guide page failed to load: ${e.errorCode}")
                    done()
                }
            }

            // The WebView renderer crashed or was killed: drop the view and go to the permission screen.
            override fun onRenderProcessGone(v: WebView, detail: RenderProcessGoneDetail): Boolean {
                Log.w(TAG, "guide renderer gone (crash=${detail.didCrash()})")
                if (web === v) {
                    (v.parent as? android.view.ViewGroup)?.removeView(v)
                    v.destroy()
                    web = null
                }
                done()
                return true
            }
        }
        view.addJavascriptInterface(Bridge(), "OsraGuide")
        val query = Uri.Builder()
            .appendQueryParameter("grant", grant)
            .apply { if (substep != null) appendQueryParameter("substep", substep) }
            .appendQueryParameter("sdk", Build.VERSION.SDK_INT.toString())
            .appendQueryParameter("maker", Build.MANUFACTURER.orEmpty())
            .appendQueryParameter("brand", Build.BRAND.orEmpty())
            .appendQueryParameter("model", Build.MODEL.orEmpty())
            .appendQueryParameter("device", Build.DEVICE.orEmpty())
            .appendQueryParameter("oneui", prop("ro.build.version.oneui"))
            .appendQueryParameter("miui", prop("ro.miui.ui.version.name"))
            .appendQueryParameter("hyperos", prop("ro.mi.os.version.name"))
            .appendQueryParameter("coloros", prop("ro.build.version.oplusrom"))
            .appendQueryParameter("magic", prop("ro.build.version.magic"))
            .appendQueryParameter("tranos", prop("ro.tranos.version"))
            .appendQueryParameter("realmeui", prop("ro.build.version.realmeui"))
            .appendQueryParameter("funtouch", prop("ro.vivo.os.version"))
            .build().encodedQuery.orEmpty()
        val url = "$GUIDE_URL?$query"
        setContentView(view)
        view.loadUrl(url)
    }

    override fun onDestroy() {
        web?.let {
            it.removeJavascriptInterface("OsraGuide")
            it.destroy()
        }
        web = null
        super.onDestroy()
    }

    private inner class Bridge {
        @JavascriptInterface fun onContinue() = done()
        @JavascriptInterface fun onSkip() = done()
        @JavascriptInterface fun onUnavailable(reason: String?) {
            Log.i(TAG, "no guide: ${reason.orEmpty().take(80)}")
            done()
        }
        // Pack and match level only (e.g. "flip4 / exact"), no personal data.
        @JavascriptInterface fun onResolved(json: String?) { Log.i(TAG, json.orEmpty().take(200)) }
    }

    private fun done() {
        runOnUiThread {
            setResult(RESULT_OK, Intent().putExtra(PermissionGuideGate.EXTRA_GRANT, grant))
            if (!isFinishing) finish()
        }
    }

    private fun prop(key: String): String = runCatching {
        Class.forName("android.os.SystemProperties").getMethod("get", String::class.java).invoke(null, key) as String
    }.getOrDefault("")

    private companion object {
        const val TAG = "PermissionGuide"
        const val GUIDE_URL = "file:///android_asset/permission_guide/guide.html"
    }
}
