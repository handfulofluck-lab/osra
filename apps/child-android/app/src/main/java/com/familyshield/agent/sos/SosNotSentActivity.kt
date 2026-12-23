package com.familyshield.agent.sos

import android.content.Context
import android.content.Intent
import android.os.Bundle
import android.view.WindowManager
import androidx.activity.ComponentActivity
import androidx.activity.OnBackPressedCallback
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import com.familyshield.agent.R
import com.familyshield.agent.sos.SosDeliveryProgress.Status

/**
 * #2030: the words for an SOS that can no longer be sent, after the SOS screen was closed. Unlike [SosActivity] it must
 * never show over the locked screen: see [SosNotSentNotice].
 */
class SosNotSentActivity : ComponentActivity() {

    private var status by mutableStateOf(Status.FAILED)

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // The words say that the child asked for help: no screenshot, and nothing in the list of recent apps.
        window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        status = statusOf(intent)
        onBackPressedDispatcher.addCallback(this, object : OnBackPressedCallback(true) {
            override fun handleOnBackPressed() = close()
        })
        setContent {
            MaterialTheme {
                Surface(modifier = Modifier.fillMaxSize(), color = Color(0xFF131318)) {
                    SosNotSentScreen(
                        words = sosWordsFor(status, mayHaveInternet = true, quickTries = false),
                        onSos = {
                            startActivity(SosActivity.countdownIntent(this))
                            close()
                        },
                        onClose = ::close,
                    )
                }
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        status = statusOf(intent)
    }

    override fun onStart() {
        super.onStart()
        // Never over OSRA's Lock. The words stay waiting, and LockActivity opens them when Lock ends.
        if (SosNotSentNotice.isLocked(this)) finish()
    }

    /** The child has pressed "Close", Back or SOS. */
    private fun close() {
        SosNotSentNotice.clear(this)
        finish()
    }

    companion object {
        private const val EXTRA_STATUS = "status"

        /** In a task of its own, so that the main app's entry in the recent apps never shows it. */
        internal fun intent(context: Context, status: Status): Intent =
            Intent(context, SosNotSentActivity::class.java).putExtra(EXTRA_STATUS, status.name)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)

        private fun statusOf(intent: Intent): Status =
            Status.entries.firstOrNull { it.name == intent.getStringExtra(EXTRA_STATUS) && it.notSent } ?: Status.FAILED
    }
}

@Composable
private fun SosNotSentScreen(words: SosWords, onSos: () -> Unit, onClose: () -> Unit) {
    Column(
        modifier = Modifier.fillMaxSize().windowInsetsPadding(WindowInsets.safeDrawing)
            .verticalScroll(rememberScrollState()).padding(32.dp),
        verticalArrangement = Arrangement.Center,
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Text(
            text = stringResource(words.title),
            style = MaterialTheme.typography.headlineMedium,
            color = Color(0xFFEF9A9A),
            textAlign = TextAlign.Center,
        )
        if (words.body != null) {
            Spacer(modifier = Modifier.height(16.dp))
            Text(text = stringResource(words.body), color = Color(0xFFAEB0B8), textAlign = TextAlign.Center)
        }
        Spacer(modifier = Modifier.height(40.dp))
        SosButton(onSos)
        Spacer(modifier = Modifier.height(40.dp))
        TextButton(onClick = onClose) {
            Text(stringResource(R.string.sos_close), color = Color.White)
        }
    }
}
