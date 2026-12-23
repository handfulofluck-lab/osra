package com.familyshield.agent.sos

import android.content.Context
import android.content.Intent
import android.os.Bundle
import androidx.activity.ComponentActivity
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
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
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

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val status = Status.entries.firstOrNull { it.name == intent.getStringExtra(EXTRA_STATUS) && it.notSent }
            ?: Status.FAILED
        setContent {
            MaterialTheme {
                Surface(modifier = Modifier.fillMaxSize(), color = Color(0xFF131318)) {
                    SosNotSentScreen(
                        words = sosWordsFor(status, mayHaveInternet = true, quickTries = false),
                        onSos = {
                            startActivity(Intent(this, SosActivity::class.java))
                            finish()
                        },
                        onClose = ::finish,
                    )
                }
            }
        }
    }

    override fun onResume() {
        super.onResume()
        SosNotSentNotice.clear(this)
    }

    companion object {
        private const val EXTRA_STATUS = "status"

        internal fun intent(context: Context, status: Status): Intent =
            Intent(context, SosNotSentActivity::class.java).putExtra(EXTRA_STATUS, status.name)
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
        Button(onClick = onSos, colors = ButtonDefaults.buttonColors(containerColor = Color(0xFFD32F2F))) {
            Text(stringResource(R.string.sos_button), style = MaterialTheme.typography.displaySmall)
        }
        Spacer(modifier = Modifier.height(40.dp))
        TextButton(onClick = onClose) {
            Text(stringResource(R.string.sos_close), color = Color.White)
        }
    }
}
