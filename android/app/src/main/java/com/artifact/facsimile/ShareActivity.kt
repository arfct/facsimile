package com.artifact.facsimile

import android.content.Intent
import android.net.Uri
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.core.content.IntentCompat
import androidx.core.content.pm.ShortcutManagerCompat
import androidx.lifecycle.lifecycleScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * The share target: text, a link, one image or several. Opens the FAX sheet,
 * with the recipient filled when the user chose one of the sharing shortcuts.
 */
class ShareActivity : ComponentActivity() {
    private var content by mutableStateOf<SharedContent?>(null)

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        val machine = Machine.get(this)
        val to = recipientOf(intent)
        logInfo(Tag.SHARE, "Share ${intent.action} ${intent.type}, shortcut recipient ${to != null}")
        lifecycleScope.launch {
            content = withContext(Dispatchers.IO) { read(intent) }
        }
        setContent {
            FacsimileTheme {
                content?.let { c -> ComposeSheet(machine, c, to) { finish() } }
            }
        }
    }

    private fun recipientOf(intent: Intent): String? =
        intent.getStringExtra(EXTRA_TO)
            ?: Shortcuts.number(intent.getStringExtra(ShortcutManagerCompat.EXTRA_SHORTCUT_ID))

    private fun read(intent: Intent): SharedContent {
        val text = listOfNotNull(
            intent.getStringExtra(Intent.EXTRA_SUBJECT),
            intent.getCharSequenceExtra(Intent.EXTRA_TEXT)?.toString(),
        ).filter { it.isNotBlank() }.distinct().joinToString("\n\n").ifBlank { null }
        val uris: List<Uri> = when (intent.action) {
            Intent.ACTION_SEND -> listOfNotNull(IntentCompat.getParcelableExtra(intent, Intent.EXTRA_STREAM, Uri::class.java))
            Intent.ACTION_SEND_MULTIPLE ->
                IntentCompat.getParcelableArrayListExtra(intent, Intent.EXTRA_STREAM, Uri::class.java).orEmpty()
            else -> emptyList()
        }
        val images = uris.take(MAX_PHOTOS).mapNotNull { ImageScaler.load(this, it) }
        return SharedContent(text, images)
    }

    companion object {
        const val EXTRA_TO = "com.artifact.facsimile.extra.TO"

        /** The renderer stacks photos down the sheet; a few is plenty. */
        const val MAX_PHOTOS = 4
    }
}
