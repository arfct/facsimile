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
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.foundation.selection.toggleable
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.semantics.Role
import java.util.concurrent.ConcurrentHashMap
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.cancel
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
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

/** A photo on the FAX sheet and how it is dithered; removing the photo removes its choice. */
data class AttachedPhoto(val image: Bitmap, val dither: Dither.Choice = Dither.Choice())

/**
 * The FAX sheet's dithered photos, drawn once per photo and dithered once per
 * method and options, off the main thread. A failed dither fails only itself.
 */
class DitherCache {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private val grays = ConcurrentHashMap<Bitmap, Deferred<Dither.Gray>>()
    private val dots = ConcurrentHashMap<Pair<Bitmap, Dither.Choice>, Deferred<ImageBitmap>>()

    suspend fun get(image: Bitmap, choice: Dither.Choice): ImageBitmap =
        dots.computeIfAbsent(image to choice) {
            scope.async {
                val gray = grays.computeIfAbsent(image) { scope.async { Dither.gray(image) } }.await()
                Dither.bitmap(gray, choice).asImageBitmap()
            }
        }.await()

    /** Forgets every photo but [images] (Bitmap equality is identity). */
    fun keep(images: List<Bitmap>) {
        grays.keys.retainAll { it in images }
        dots.keys.retainAll { it.first in images }
    }

    fun close() = scope.cancel()
}

/** The state of one compose sheet, as iOS's Composer. */
sealed interface SendState {
    data object Editing : SendState
    data object Sending : SendState
    data class Sent(val ref: String) : SendState
    /** A self send printed on this phone: no reference, as it went through no server. */
    data object Printed : SendState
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
 * The FAX sheet: TO, RE, FORM and the message. The in-app FAX button and the
 * share target both open it. FORM is a pager of cover previews drawn with the
 * bundled renderer ([CoverPager]); the fax itself is rendered by the
 * receiving machine.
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
            initial ?: (if (BuildConfig.DEBUG) DebugHooks.Compose.to else null) ?: initialTo?.let { to ->
                recents.firstOrNull { it.number == to } ?: machine.people.value.firstOrNull { it.recipient.number == to }?.recipient ?: Recipient(null, to)
            } ?: recents.firstOrNull(),
        )
    }
    // A debug build opens on the form, RE and message of the launch extras (DebugHooks.Compose).
    val debug = if (BuildConfig.DEBUG) DebugHooks.Compose else null
    var form by remember { mutableStateOf(debug?.form ?: FaxForm.NONE) }
    var re by remember { mutableStateOf(debug?.re.orEmpty()) }
    var typed by remember { mutableStateOf(debug?.message.orEmpty()) }
    var state by remember { mutableStateOf<SendState>(SendState.Editing) }
    var picking by remember { mutableStateOf(false) }
    // The device MYSELF prints on (docs/plans/2026-12-19-print-to-myself.md, Decision 2).
    var target by remember { mutableStateOf<SelfTarget?>(null) }
    // Opened on MYSELF (the share sheet's MYSELF shortcut, or `show=myself`), the sheet opens
    // on the device list rather than guessing a device: the person picks where it prints.
    var choosingDevice by remember { mutableStateOf(recipient?.number?.let { it == machine.config.value?.number } == true) }
    var photos by remember { mutableStateOf(content.images.take(SharedContent.MAX_PHOTOS).map { AttachedPhoto(it, DebugHooks.composeDither) }) }
    var previewing by remember { mutableStateOf(DebugHooks.composePreview?.takeIf { it in photos.indices }) }
    val dithers = remember { DitherCache() }
    DisposableEffect(dithers) { onDispose { dithers.close() } }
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
            val picked = withContext(Dispatchers.IO) { uris.take(left).mapNotNull { ImageScaler.load(context, it) } }.map { AttachedPhoto(it) }
            photos = (photos + picked).take(SharedContent.MAX_PHOTOS)
            logInfo(Tag.SHARE, "Photos attached: ${photos.size}")
        }
    }
    // A message is typed unless another app shared text or a link.
    val typesMessage = content.message.isEmpty()
    val registered = config?.isRegistered == true
    // To MYSELF, or another of the account's addresses: the fax prints the
    // content alone, so no form is offered or sent.
    val isSelf = recipient?.let { r -> config?.isOwn(r.number) } == true
    // MYSELF is this machine's claimed number, and goes to the device picked. Another of the
    // account's addresses typed in goes through the server to every machine, as before.
    val isMyself = recipient != null && recipient?.number == config?.number
    val canSend = recipient != null && registered && state != SendState.Sending && (!isMyself || target != null)

    if (picking) {
        RecipientPicker(
            region = machine.region(),
            ownNumber = config?.number,
            people = people.map { it.recipient },
            recents = recents,
            onPick = {
                recipient = it
                target = null
                picking = false
                // This machine's own number, typed in, also goes to a device picked.
                if (it.number == config?.number) choosingDevice = true
            },
            onMyself = {
                picking = false
                choosingDevice = true
            },
            onBack = { picking = false },
        )
        return
    }
    if (choosingDevice) {
        SelfDeviceList(
            machine = machine,
            onPick = { t ->
                config?.number?.let { recipient = Recipient(Recipient.MYSELF_NAME, it) }
                target = t
                choosingDevice = false
            },
            onBack = { choosingDevice = false },
        )
        return
    }
    BackHandler(onBack = onDone)

    fun send() {
        val r = recipient ?: return
        val t = target?.takeIf { isMyself }
        state = SendState.Sending
        if (t != null && t.isLocal) {
            // Printed here: no server, no line sound, nothing kept in SENT.
            val c = config ?: return
            scope.launch {
                state = try {
                    val error = SelfPrint.print(
                        context,
                        c,
                        t,
                        re = re,
                        message = if (typesMessage) typed else content.message,
                        images = photos.map { it.image },
                        dithers = photos.map { it.dither },
                    )
                    if (error == null) SendState.Printed else SendState.Failed("NOT PRINTED. ${error.uppercase()}")
                } catch (e: CancellationException) {
                    throw e
                } catch (e: Exception) {
                    logError(Tag.SHARE, "Self print failed: ${e.message}")
                    SendState.Failed("NOT PRINTED. ${(e.message ?: e.javaClass.simpleName).uppercase()}")
                }
            }
            return
        }
        // The number dialled as it reads; an email address has no number to
        // dial and gets the handshake alone.
        FaxLineSound.send(context, if (r.number.startsWith("+")) PhoneNumber.display(r.number) else "")
        scope.launch {
            state = try {
                val sent = Sender(config, machine.sentStore).send(
                    to = listOf(r.number),
                    names = listOf(r.name),
                    form = if (isSelf) FaxForm.NONE else form,
                    re = re,
                    message = if (typesMessage) typed else content.message,
                    images = photos.map { it.image },
                    dithers = photos.map { it.dither },
                    // Another machine of the account picked under MYSELF: it alone receives it.
                    machines = (t as? SelfTarget.Remote)?.let { listOf(it.machineId) },
                )
                val refused = sent.recipients.firstOrNull { it.status == "404" || it.error == "unclaimed" }
                machine.reloadSent()
                if (refused == null) machine.remember(r)
                if (refused != null) {
                    FaxLineSound.stop()
                    SendState.Failed(unclaimed(r))
                } else {
                    SendState.Sent(sent.ref)
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                FaxLineSound.stop()
                logError(Tag.SHARE, "Send failed: ${e.message}")
                SendState.Failed(sendFailure(e, r))
            }
        }
    }

    Column(
        Modifier.fillMaxSize().background(MaterialTheme.colorScheme.background).statusBarsPadding().navigationBarsPadding().imePadding(),
    ) {
        val sent = state is SendState.Sent || state is SendState.Printed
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
                val t = target
                if (r != null && isMyself) {
                    val me = Recipient.MYSELF_NAME.uppercase()
                    Text(if (t != null) "$me: ${t.label}" else "$me: CHOOSE", maxLines = 1)
                } else if (r != null) {
                    Text(r.name?.uppercase() ?: PhoneNumber.display(r.number), maxLines = 1)
                } else {
                    Text("CHOOSE", fontWeight = FontWeight.SemiBold)
                }
            }
            HorizontalDivider()
            OutlinedTextField(
                value = re,
                onValueChange = { re = it },
                label = { Text("RE") },
                singleLine = true,
                keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.Characters),
                modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 12.dp),
            )
            if (!isSelf) {
                SectionLabel("FORM")
                CoverPager(
                    form = form,
                    onForm = { form = it },
                    input = CoverInput.of(recipient, config, re, if (typesMessage) typed else content.message, photos),
                    photos = photos.map { it.image },
                )
            }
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
                    photos.forEachIndexed { index, photo ->
                        PhotoThumb(photo, index, dithers, onOpen = { previewing = index }) {
                            photos = photos.filterIndexed { i, _ -> i != index }
                            dithers.keep(photos.map { it.image })
                        }
                    }
                }
            }
            previewing?.let { index ->
                photos.getOrNull(index)?.let { photo ->
                    PhotoPreview(
                        photo,
                        index,
                        dithers,
                        onChoice = { choice ->
                            photos = photos.mapIndexed { i, p -> if (i == index) p.copy(dither = choice) else p }
                        },
                    ) { previewing = null }
                }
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
                    Text(if (target?.takeIf { isMyself }?.isLocal == true) "PRINTING" else "SENDING")
                }
                is SendState.Sent -> Notice(if (s.ref.isEmpty()) "SENT" else "SENT. REF ${s.ref}")
                SendState.Printed -> Notice(if (target == SelfTarget.OnScreen) "PRINTED ON SCREEN" else "PRINTED")
                is SendState.Failed -> Notice(s.message)
            }
        }
    }
}

/**
 * An attached photo in black and white, as it prints by its chosen method. A
 * tap opens it large; a long press opens its menu, which removes it.
 */
@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun PhotoThumb(photo: AttachedPhoto, index: Int, cache: DitherCache, onOpen: () -> Unit, onRemove: () -> Unit) {
    var menu by remember { mutableStateOf(false) }
    val dithered by produceState<ImageBitmap?>(null, photo.image, photo.dither) {
        value = cache.get(photo.image, photo.dither)
    }
    Box {
        Box(
            Modifier.size(72.dp).background(Color.White).border(0.5.dp, MaterialTheme.colorScheme.outlineVariant)
                .combinedClickable(onClick = onOpen, onLongClick = { menu = true })
                .semantics { contentDescription = "PHOTO ${index + 1}, ${photo.dither.method.label}" },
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

/**
 * One photo full width, dithered at the dots it prints at, each dot sharp.
 * Swiping sideways goes through the methods; the page shown is the photo's
 * method. AUTO LEVELS, HIGH CONTRAST and STANDARD MODE under it apply to
 * this photo, on every page.
 */
@Composable
private fun PhotoPreview(photo: AttachedPhoto, index: Int, cache: DitherCache, onChoice: (Dither.Choice) -> Unit, onDone: () -> Unit) {
    val methods = Dither.Method.entries
    val pager = rememberPagerState(initialPage = photo.dither.method.ordinal) { methods.size }
    val current by rememberUpdatedState(photo)
    val choose by rememberUpdatedState(onChoice)
    LaunchedEffect(pager) {
        snapshotFlow { pager.settledPage }.collect { page ->
            val method = methods[page]
            if (current.dither.method != method) choose(current.dither.copy(method = method))
        }
    }
    Dialog(onDismissRequest = onDone, properties = DialogProperties(usePlatformDefaultWidth = false)) {
        Column(Modifier.fillMaxSize().background(MaterialTheme.colorScheme.background).statusBarsPadding().navigationBarsPadding()) {
            Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                Text("PHOTO ${index + 1}", fontWeight = FontWeight.SemiBold, modifier = Modifier.weight(1f))
                Text("DONE", fontWeight = FontWeight.SemiBold, modifier = Modifier.clickable(onClick = onDone).padding(12.dp))
            }
            HorizontalPager(pager, Modifier.fillMaxWidth().weight(1f), beyondViewportPageCount = 1, key = { methods[it].wire }) { page ->
                val method = methods[page]
                val choice = photo.dither.copy(method = method)
                val dithered by produceState<ImageBitmap?>(null, photo.image, choice) {
                    value = cache.get(photo.image, choice)
                }
                Column(Modifier.fillMaxSize()) {
                    Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                        Text(method.label, fontWeight = FontWeight.SemiBold, modifier = Modifier.weight(1f))
                        Text("${page + 1}/${methods.size}", color = MaterialTheme.colorScheme.secondary)
                    }
                    Column(Modifier.fillMaxWidth().weight(1f).background(Color.White).verticalScroll(rememberScrollState())) {
                        val bitmap = dithered
                        if (bitmap != null) {
                            Image(
                                bitmap,
                                contentDescription = "PHOTO ${index + 1} IN BLACK AND WHITE, ${method.label}",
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
            val d = photo.dither
            OptionSwitch("AUTO LEVELS", d.levels) { onChoice(d.copy(levels = it)) }
            OptionSwitch("HIGH CONTRAST", d.contrast) { onChoice(d.copy(contrast = it)) }
            OptionSwitch("STANDARD MODE", d.standard) { onChoice(d.copy(standard = it)) }
        }
    }
}

/** One of the preview's options: its name and a switch, the whole row a toggle. */
@Composable
private fun OptionSwitch(label: String, on: Boolean, onChange: (Boolean) -> Unit) {
    Row(
        Modifier.fillMaxWidth().heightIn(min = 48.dp)
            .toggleable(value = on, role = Role.Switch, onValueChange = onChange)
            .padding(horizontal = 16.dp, vertical = 4.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(label, fontWeight = FontWeight.SemiBold, modifier = Modifier.weight(1f))
        Switch(
            checked = on,
            onCheckedChange = null,
            colors = SwitchDefaults.colors(
                checkedTrackColor = Palette.ink,
                checkedThumbColor = Palette.paper,
                checkedBorderColor = Palette.ink,
            ),
        )
    }
}

@Composable
private fun Notice(text: String) {
    Text(text, modifier = Modifier.fillMaxWidth().padding(16.dp))
}

/**
 * The TO sheet: a search over MYSELF (this machine's own number, which opens
 * the device list through [onMyself]), the saved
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
    onMyself: (() -> Unit)? = null,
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
                // MYSELF opens the device list, where one is given.
                item("myself") { RecipientRow(me) { onMyself?.invoke() ?: onPick(it) } }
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
