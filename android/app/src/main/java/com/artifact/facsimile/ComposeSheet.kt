package com.artifact.facsimile

import android.graphics.Bitmap
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.Image
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.layout.Box
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.window.DialogProperties
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.FilterQuality
import androidx.compose.ui.graphics.Color
import androidx.compose.runtime.produceState
import androidx.compose.foundation.border
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/** What another app shared: text, a link, photos. */
data class SharedContent(val text: String? = null, val images: List<Bitmap> = emptyList()) {
    val message: String get() = Payload.message(text, null)

    companion object {
        /** The most photos one fax carries, shared or picked, as on iOS. */
        const val MAX_PHOTOS = 4
    }
}

/** The state of one compose sheet, as iOS's Composer. */
sealed interface SendState {
    data object Editing : SendState
    data object Sending : SendState
    data class Sent(val ref: String) : SendState
    data class Failed(val message: String) : SendState
}

/**
 * A 403 `unverified` from the server: this machine was claimed before
 * verification, or without a code, and may not send until it is claimed again.
 */
const val UNVERIFIED_TEXT = "NOT SENT. THIS MACHINE'S FAX NO. IS NOT VERIFIED. CLAIM IT AGAIN WITH A CODE TO SEND."

fun isUnverified(e: Throwable): Boolean = e is ApiError && e.status == 403 && e.body == "unverified"

/** The message shown when sending fails; a 404 for the recipient is said plainly. */
fun sendFailure(e: Throwable, recipient: Recipient): String = when {
    e is ApiError && e.status == 404 -> unclaimed(recipient)
    isUnverified(e) -> UNVERIFIED_TEXT
    else -> "NOT SENT. ${(e.message ?: e.javaClass.simpleName).uppercase()}"
}

/**
 * A recipient the server refused (404): a handle it does not know, or the
 * review address. A number nobody has claimed yet is not refused: the server
 * holds the fax for it (202) and the sent roll shows it WAITING.
 */
fun unclaimed(recipient: Recipient): String =
    if (recipient.handle != null) "NO MACHINE HAS THE HANDLE ${recipient.handle}." else "NO MACHINE HAS CLAIMED ${PhoneNumber.display(recipient.number)}."

/**
 * The FAX sheet: TO, FORM, RE and the message. The in-app FAX button and the
 * share target both open it. It renders nothing; the receiving machine does.
 */
@Composable
fun ComposeSheet(
    machine: Machine,
    content: SharedContent,
    initialTo: String?,
    initial: Recipient? = null,
    onDone: () -> Unit,
) {
    val config by machine.config.collectAsState()
    val people by machine.people.collectAsState()
    val scope = rememberCoroutineScope()
    val recents = remember { machine.store.recentRecipients() }
    var recipient by remember {
        mutableStateOf(
            initial ?: initialTo?.let { to ->
                recents.firstOrNull { it.number == to } ?: machine.people.value.firstOrNull { it.recipient.number == to }?.recipient ?: Recipient(null, to)
            } ?: recents.firstOrNull(),
        )
    }
    var form by remember { mutableStateOf(FaxForm.NONE) }
    var re by remember { mutableStateOf("") }
    var typed by remember { mutableStateOf("") }
    var state by remember { mutableStateOf<SendState>(SendState.Editing) }
    var picking by remember { mutableStateOf(false) }
    var photos by remember { mutableStateOf(content.images.take(SharedContent.MAX_PHOTOS)) }
    var previewing by remember { mutableStateOf<Int?>(null) }
    val context = LocalContext.current
    // The system photo picker: no storage permission, and it returns only
    // what is chosen. The limit is fixed when the launcher is made, so what
    // comes back is cut to the photos left.
    val photoPicker = rememberLauncherForActivityResult(
        ActivityResultContracts.PickMultipleVisualMedia(SharedContent.MAX_PHOTOS),
    ) { uris ->
        if (uris.isEmpty()) return@rememberLauncherForActivityResult
        scope.launch {
            val left = SharedContent.MAX_PHOTOS - photos.size
            val picked = withContext(Dispatchers.IO) { uris.take(left).mapNotNull { ImageScaler.load(context, it) } }
            photos = (photos + picked).take(SharedContent.MAX_PHOTOS)
            logInfo(Tag.SHARE, "Photos attached: ${photos.size}")
        }
    }
    // A message is typed unless another app shared text or a link.
    val typesMessage = content.message.isEmpty()
    val registered = config?.isRegistered == true
    val canSend = recipient != null && registered && state != SendState.Sending

    if (picking) {
        RecipientPicker(
            region = machine.region(),
            ownNumber = config?.number,
            people = people.map { it.recipient },
            recents = recents,
            onPick = {
                recipient = it
                picking = false
            },
            onBack = { picking = false },
        )
        return
    }
    BackHandler(onBack = onDone)

    fun send() {
        val r = recipient ?: return
        state = SendState.Sending
        scope.launch {
            state = try {
                val sent = Sender(config, machine.sentStore).send(
                    to = listOf(r.number),
                    names = listOf(r.name),
                    form = form,
                    re = re,
                    message = if (typesMessage) typed else content.message,
                    images = photos,
                )
                val refused = sent.recipients.firstOrNull { it.status == "404" || it.error == "unclaimed" }
                machine.reloadSent()
                if (refused == null) machine.remember(r)
                if (refused != null) {
                    SendState.Failed(unclaimed(r))
                } else {
                    SendState.Sent(sent.ref)
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                logError(Tag.SHARE, "Send failed: ${e.message}")
                SendState.Failed(sendFailure(e, r))
            }
        }
    }

    Column(
        Modifier.fillMaxSize().background(MaterialTheme.colorScheme.background).statusBarsPadding().navigationBarsPadding().imePadding(),
    ) {
        val sent = state is SendState.Sent
        SheetBar(
            title = "FAX",
            leading = if (sent) null else "CANCEL" to onDone,
            trailing = if (sent) "DONE" to onDone else "SEND" to { send() },
            trailingEnabled = sent || canSend,
        )
        Column(Modifier.verticalScroll(rememberScrollState())) {
            Row(
                Modifier.fillMaxWidth().clickable { picking = true }.padding(horizontal = 16.dp, vertical = 16.dp),
                horizontalArrangement = Arrangement.SpaceBetween,
            ) {
                Text("TO", color = MaterialTheme.colorScheme.secondary)
                val r = recipient
                if (r != null) {
                    Text(r.name?.uppercase() ?: PhoneNumber.display(r.number), maxLines = 1)
                } else {
                    Text("CHOOSE", fontWeight = FontWeight.SemiBold)
                }
            }
            HorizontalDivider()
            SectionLabel("FORM")
            SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth().padding(horizontal = 16.dp)) {
                FaxForm.entries.forEachIndexed { i, f ->
                    SegmentedButton(
                        selected = form == f,
                        onClick = { form = f },
                        shape = SegmentedButtonDefaults.itemShape(i, FaxForm.entries.size),
                        colors = SegmentedButtonDefaults.colors(
                            activeContainerColor = Palette.ink,
                            activeContentColor = Palette.paper,
                        ),
                        icon = {},
                    ) { Text(f.label, style = MaterialTheme.typography.labelSmall, maxLines = 1) }
                }
            }
            OutlinedTextField(
                value = re,
                onValueChange = { re = it },
                label = { Text("RE") },
                singleLine = true,
                keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.Characters),
                modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 12.dp),
            )
            SectionLabel("MESSAGE")
            if (typesMessage) {
                OutlinedTextField(
                    value = typed,
                    onValueChange = { typed = it },
                    minLines = 3,
                    maxLines = 10,
                    modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp),
                )
            }
            if (content.message.isNotEmpty()) {
                Text(
                    content.message,
                    style = MaterialTheme.typography.bodySmall,
                    maxLines = 8,
                    modifier = Modifier.padding(horizontal = 16.dp),
                )
            }
            if (photos.isNotEmpty()) {
                Row(
                    Modifier.horizontalScroll(rememberScrollState()).padding(horizontal = 16.dp, vertical = 8.dp),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    photos.forEachIndexed { index, image ->
                        PhotoThumb(image, index, onOpen = { previewing = index }) {
                            photos = photos.filterIndexed { i, _ -> i != index }
                        }
                    }
                }
            }
            previewing?.let { index ->
                photos.getOrNull(index)?.let { PhotoPreview(it, index) { previewing = null } }
            }
            val photosLeft = SharedContent.MAX_PHOTOS - photos.size
            val canPick = photosLeft > 0 && state != SendState.Sending
            Text(
                if (photos.isEmpty()) "ADD PHOTOS" else "ADD MORE PHOTOS",
                fontWeight = FontWeight.SemiBold,
                color = if (canPick) MaterialTheme.colorScheme.onBackground else MaterialTheme.colorScheme.secondary,
                modifier = Modifier.fillMaxWidth().heightIn(min = 48.dp)
                    .clickable(enabled = canPick) {
                        photoPicker.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly))
                    }
                    .padding(horizontal = 16.dp, vertical = 14.dp),
            )
            if (!registered) {
                Notice("THIS MACHINE IS NOT SET UP. OPEN FACSIMILE FIRST.")
            }
            when (val s = state) {
                SendState.Editing -> Unit
                SendState.Sending -> Row(Modifier.padding(16.dp), verticalAlignment = Alignment.CenterVertically) {
                    CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp)
                    Spacer(Modifier.size(12.dp))
                    Text("SENDING")
                }
                is SendState.Sent -> Notice(if (s.ref.isEmpty()) "SENT" else "SENT. REF ${s.ref}")
                is SendState.Failed -> Notice(s.message)
            }
        }
    }
}

/** An attached photo in black and white, as it prints. A tap opens it large; a long press opens its menu, which removes it. */
@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun PhotoThumb(image: Bitmap, index: Int, onOpen: () -> Unit, onRemove: () -> Unit) {
    var menu by remember { mutableStateOf(false) }
    val dithered by produceState<ImageBitmap?>(null, image) {
        value = withContext(Dispatchers.Default) { Dither.atkinson(image).asImageBitmap() }
    }
    Box {
        Box(
            Modifier.size(72.dp).background(Color.White).border(0.5.dp, MaterialTheme.colorScheme.outlineVariant)
                .combinedClickable(onClick = onOpen, onLongClick = { menu = true })
                .semantics { contentDescription = "PHOTO ${index + 1}" },
        ) {
            dithered?.let {
                Image(it, contentDescription = null, contentScale = ContentScale.Crop, filterQuality = FilterQuality.None, modifier = Modifier.fillMaxSize())
            }
        }
        DropdownMenu(expanded = menu, onDismissRequest = { menu = false }) {
            DropdownMenuItem(text = { Text("REMOVE") }, onClick = {
                menu = false
                onRemove()
            })
        }
    }
}

/** One photo full width, dithered at the dots it prints at, each dot sharp. */
@Composable
private fun PhotoPreview(image: Bitmap, index: Int, onDone: () -> Unit) {
    val dithered by produceState<ImageBitmap?>(null, image) {
        value = withContext(Dispatchers.Default) { Dither.atkinson(image).asImageBitmap() }
    }
    Dialog(onDismissRequest = onDone, properties = DialogProperties(usePlatformDefaultWidth = false)) {
        Column(Modifier.fillMaxSize().background(MaterialTheme.colorScheme.background).statusBarsPadding().navigationBarsPadding()) {
            Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                Text("PHOTO ${index + 1}", fontWeight = FontWeight.SemiBold, modifier = Modifier.weight(1f))
                Text("DONE", fontWeight = FontWeight.SemiBold, modifier = Modifier.clickable(onClick = onDone).padding(12.dp))
            }
            Column(Modifier.fillMaxWidth().weight(1f).background(Color.White).verticalScroll(rememberScrollState())) {
                val bitmap = dithered
                if (bitmap != null) {
                    Image(
                        bitmap,
                        contentDescription = "PHOTO ${index + 1} IN BLACK AND WHITE",
                        contentScale = ContentScale.FillWidth,
                        filterQuality = FilterQuality.None,
                        modifier = Modifier.fillMaxWidth(),
                    )
                } else {
                    CircularProgressIndicator(Modifier.padding(24.dp).align(Alignment.CenterHorizontally))
                }
            }
        }
    }
}

@Composable
private fun Notice(text: String) {
    Text(text, modifier = Modifier.fillMaxWidth().padding(16.dp))
}

/**
 * The TO sheet: a search over MYSELF (this machine's own number), the saved
 * people and the recent recipients, a row for a typed number, and CHOOSE A
 * CONTACT, which opens the system's contact picker. The app holds no contacts
 * permission; the picker returns the one number chosen.
 */
@Composable
fun RecipientPicker(
    region: String?,
    ownNumber: String?,
    people: List<Recipient>,
    recents: List<Recipient>,
    onPick: (Recipient) -> Unit,
    onBack: () -> Unit,
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var search by remember { mutableStateOf("") }
    var notice by remember { mutableStateOf<String?>(null) }
    val contactPicker = rememberLauncherForActivityResult(ContactsSource.PickPhone) { uri ->
        if (uri == null) {
            logInfo(Tag.SHARE, "Contact picker closed with no number")
            return@rememberLauncherForActivityResult
        }
        scope.launch {
            when (val picked = withContext(Dispatchers.IO) { ContactsSource.read(context, uri, region) }) {
                is ContactsSource.Picked.Number -> {
                    logInfo(Tag.SHARE, "Contact picker returned a number")
                    onPick(picked.recipient)
                }
                is ContactsSource.Picked.NotAFaxNumber -> {
                    logInfo(Tag.SHARE, "Contact picker returned a number that is not a fax no.")
                    notice = "${picked.raw.ifBlank { picked.name ?: "THAT CONTACT" }.uppercase()} IS NOT A FAX NO. TYPE IT WITH ITS COUNTRY CODE ABOVE."
                }
                ContactsSource.Picked.Unreadable -> notice = "COULD NOT READ THAT CONTACT. TYPE A FAX NO. ABOVE."
            }
        }
    }
    BackHandler(onBack = onBack)

    Column(Modifier.fillMaxSize().background(MaterialTheme.colorScheme.background).statusBarsPadding().navigationBarsPadding().imePadding()) {
        SheetBar(title = "TO", leading = "CANCEL" to onBack, trailing = null)
        OutlinedTextField(
            value = search,
            onValueChange = { search = it },
            placeholder = { Text("NAME OR FAX NO.") },
            singleLine = true,
            modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp),
        )
        // A number, or (unannounced) an email address.
        val typed = PhoneNumber.address(search, region)
        val me = ownNumber?.takeIf { it.isNotEmpty() }
            ?.let { ContactsSource.filter(listOf(Recipient(Recipient.MYSELF_NAME, it)), search).firstOrNull() }
        // Keys are unique within each list (FaxStore, the saved people); the
        // distinctBy keeps a key used twice from crashing the LazyColumn.
        val saved = ContactsSource.filter(people, search).distinctBy { it.key }
        val savedNumbers = people.map { it.number }.toSet()
        val recent = ContactsSource.filter(recents, search).filter { it.number != ownNumber && it.number !in savedNumbers }.distinctBy { it.key }
        LazyColumn(Modifier.fillMaxSize()) {
            if (typed != null) {
                item("typed") { RecipientRow(Recipient(null, typed)) { onPick(it) } }
            }
            if (me != null) {
                item("myself") { RecipientRow(me) { onPick(it) } }
            }
            if (saved.isNotEmpty()) {
                item("people-h") { SectionLabel("PEOPLE") }
                items(saved, key = { "p:" + it.key }) { RecipientRow(it) { r -> onPick(r) } }
            }
            if (recent.isNotEmpty()) {
                item("recent-h") { SectionLabel("RECENT") }
                items(recent, key = { "r:" + it.key }) { RecipientRow(it) { r -> onPick(r) } }
            }
            item("contacts-h") { SectionLabel("CONTACTS") }
            item("contacts-pick") {
                Row(
                    Modifier.fillMaxWidth().heightIn(min = 56.dp).clickable {
                        notice = null
                        contactPicker.launch(Unit)
                    }.padding(horizontal = 16.dp, vertical = 8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text("CHOOSE A CONTACT", fontWeight = FontWeight.SemiBold)
                }
                HorizontalDivider(Modifier.padding(start = 16.dp))
            }
            notice?.let { text ->
                item("notice") {
                    Text(
                        text,
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.secondary,
                        modifier = Modifier.padding(16.dp),
                    )
                }
            }
        }
    }
}

@Composable
private fun RecipientRow(recipient: Recipient, onPick: (Recipient) -> Unit) {
    Column(
        Modifier.fillMaxWidth().heightIn(min = 56.dp).clickable { onPick(recipient) }.padding(horizontal = 16.dp, vertical = 8.dp),
        verticalArrangement = Arrangement.Center,
    ) {
        recipient.name?.let { Text(it.uppercase(), fontWeight = FontWeight.SemiBold) }
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            recipient.label?.let {
                Text(it.uppercase(), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.secondary)
            }
            Text(PhoneNumber.display(recipient.number), style = MaterialTheme.typography.bodySmall)
        }
    }
    HorizontalDivider(Modifier.padding(start = 16.dp))
}
