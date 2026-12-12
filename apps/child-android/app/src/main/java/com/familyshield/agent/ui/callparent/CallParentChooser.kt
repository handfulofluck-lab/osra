package com.familyshield.agent.ui.callparent

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.style.TextDirection
import androidx.compose.ui.unit.dp
import com.familyshield.agent.network.dto.ParentCallContactDto

@Composable
fun CallParentChooser(
    title: String,
    closeLabel: String,
    contacts: List<ParentCallContactDto>,
    onDismiss: () -> Unit,
    onContactSelected: (ParentCallContactDto) -> Unit,
) {
    AlertDialog(
        onDismissRequest = onDismiss,
        title = {
            Text(
                text = title,
                style = MaterialTheme.typography.titleMedium.copy(textDirection = TextDirection.Unspecified),
            )
        },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                contacts.forEach { contact ->
                    val presentation = CallParentPolicy.presentation(contact)
                    TextButton(
                        onClick = { onContactSelected(contact) },
                        modifier = Modifier.fillMaxWidth(),
                    ) {
                        Column(
                            modifier = Modifier.fillMaxWidth(),
                            horizontalAlignment = Alignment.Start,
                        ) {
                            Text(
                                text = presentation.displayName,
                                style = MaterialTheme.typography.titleMedium.copy(
                                    textDirection = TextDirection.Unspecified,
                                ),
                            )
                            Text(
                                text = presentation.phoneE164,
                                style = MaterialTheme.typography.bodyMedium.copy(
                                    textDirection = TextDirection.Unspecified,
                                ),
                            )
                        }
                    }
                }
            }
        },
        confirmButton = {
            TextButton(onClick = onDismiss) {
                Text(text = closeLabel)
            }
        },
    )
}

/**
 * #1440: shown when the child taps "Call a parent" before any parent has added a verified phone
 * number, replacing the previous empty dialer launch.
 */
@Composable
fun CallParentNoNumberDialog(
    title: String,
    body: String,
    closeLabel: String,
    onDismiss: () -> Unit,
) {
    AlertDialog(
        onDismissRequest = onDismiss,
        title = {
            Text(
                text = title,
                style = MaterialTheme.typography.titleMedium.copy(textDirection = TextDirection.Unspecified),
            )
        },
        text = {
            Text(
                text = body,
                style = MaterialTheme.typography.bodyMedium.copy(textDirection = TextDirection.Unspecified),
            )
        },
        confirmButton = {
            TextButton(onClick = onDismiss) {
                Text(text = closeLabel)
            }
        },
    )
}
