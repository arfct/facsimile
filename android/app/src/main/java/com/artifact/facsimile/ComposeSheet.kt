package com.artifact.facsimile

import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.text.style.TextAlign
import android.graphics.Bitmap
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.annotation.DrawableRes
import androidx.compose.foundation.Image
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.safeDrawingPadding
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
import androidx.compose.foundation.selection.selectable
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
import androidx.compose.material3.Icon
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
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.FilterQuality
import androidx.compose.ui.graphics.Color
import androidx.compose.runtime.produceState
import androidx.compose.foundation.border
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.res.painterResource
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

/**
 * A photo on the FAX sheet: its [source] (decoded up to 1728 pixels wide), how
 * it is cropped and dithered, and [image], the crop cut from the source and
 * scaled to 576 pixels wide at most: what the sheet, the dither preview, the
 * send and a print on this phone all take (docs/plans/2026-12-19-photo-crop.md).
 * Removing the photo removes its choices.
 */
data class AttachedPhoto(
    val source: Bitmap,
    val crop: PhotoCrop = PhotoCrop.WHOLE,
    val dither: Dither.Choice = Dither.Choice(),
    val image: Bitmap = ImageScaler.cropped(source, crop),
) {
    /** This photo cut to [to]; a new [image], so the dithers are drawn again. */
    fun cropped(to: PhotoCrop): AttachedPhoto = if (to == crop) this else copy(crop = to, image = ImageScaler.cropped(source, to))
}

/**
 * The FAX sheet's dithered photos, drawn once per photo and dithered once per
 * method and options, off the main thread. A failed dither fails only itself.
 */
class DitherCache {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private val grays = ConcurrentHashMap<Pair<Bitmap, Int>, Deferred<Dither.Gray>>()
    private val dots = ConcurrentHashMap<Triple<Bitmap, Dither.Choice, Int>, Deferred<ImageBitmap>>()

    /** [image] dithered [width] dots wide: the sheet's ([PreviewDots]). */
    suspend fun get(image: Bitmap, choice: Dither.Choice, width: Int): ImageBitmap =
        dots.computeIfAbsent(Triple(image, choice, width)) {
            scope.async {
                val gray = grays.computeIfAbsent(image to width) { scope.async { Dither.gray(image, width) } }.await()
                Dither.bitmap(gray, choice).asImageBitmap()
            }
        }.await()

    /** Forgets every photo but [images] (Bitmap equality is identity). */
    fun keep(images: List<Bitmap>) {
        grays.keys.retainAll { it.first in images }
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
 * The FAX view, the whole screen. The in-app FAX button and the share target both open it.
 * The sheet of paper is the form: a pager of cover sheets drawn with the
 * bundled renderer ([CoverPager]), with RE, the message, the check boxes and
 * the photos edited on the page itself, where they will print. A self send
 * has no form and is written on the bare sheet ([BareSheet]). TO and the
 * bars stay put above and below; the page between them shrinks for the
 * keyboard and scrolls the field being typed in clear of it. The fax itself
 * is rendered by the receiving machine.
 *
 * With an attached fax (FORWARD, SEND AGAIN) the page is that fax, locked, drawn as it
 * will print now ([AttachedSheet]), and only TO can be changed. ADD COVER puts the
 * usual sheet over it, on the first form that is not NONE; the fax follows under
 * the cover on the same paper. REMOVE COVER keeps what was typed for the next one.
 *
 * A stylus draws on the sheet, and DRAW lets a finger; STICKERS go on it ([MarksBoard],
 * docs/plans/2026-12-30-draw-and-stickers.md).
 *
 * What is written is in [composer], which outlives the view. SEND calls [onSend], which closes the
 * view; with none, as from the share sheet, and for a print on this phone, the view stays and
 * shows how it went.
 */
@Composable
fun ComposeSheet(machine: Machine, composer: Composer, onSend: (() -> Unit)? = null, onDone: () -> Unit) {
    val config by machine.config.collectAsState()
    val people by machine.people.collectAsState()
    val scope = rememberCoroutineScope()
    val recents = remember { machine.store.recentRecipients() }
    val content = composer.content
    val attached = composer.attached
    val board = composer.board
    val recipient = composer.recipient
    val target = composer.target
    val state = composer.state
    val photos = composer.photos
    val covered = composer.covered
    // The forms in picker order, read once from the active manifest.
    val forms = remember { FaxForm.all }
    val formPager = rememberPagerState(initialPage = forms.indexOf(composer.form).coerceAtLeast(0)) { forms.size }
    val formScope = rememberCoroutineScope()
    var appended by remember { mutableStateOf(0) }
    var picking by remember { mutableStateOf(false) }
    // Opened on MYSELF (the share sheet's MYSELF shortcut, or `show=myself`), the view opens
    // on the device list rather than guessing a device: the person picks where it prints.
    var choosingDevice by remember { mutableStateOf(composer.isMyself && target == null) }
    var previewing by remember { mutableStateOf(DebugHooks.composePreview?.takeIf { it in photos.indices }) }
    // The photo on the CROP screen, from 0.
    var cropping by remember { mutableStateOf(DebugHooks.composeCropOpen?.takeIf { it in photos.indices }) }
    var choosingSticker by remember { mutableStateOf(false) }
    val frame = remember { SheetFrame() }
    val lift = remember(board) { StickerLift(board, frame) { composer.attached != null } }
    val focus = LocalFocusManager.current
    val dithers = remember { DitherCache() }
    DisposableEffect(dithers) { onDispose { dithers.close() } }
    val context = LocalContext.current
    // The dots the sheet and its photos are drawn at: SD, or HD with HD PREVIEWS on, taken when the sheet opens.
    val dots = remember { PreviewDots.of(machine.hdPreviews.value) }
    // The system photo picker: no storage permission, and it returns only
    // what is chosen. The limit is fixed when the launcher is made, so what
    // comes back is cut to the photos left.
    val photoPicker = rememberLauncherForActivityResult(
        ActivityResultContracts.PickMultipleVisualMedia(SharedContent.MAX_PHOTOS),
    ) { uris ->
        if (uris.isEmpty()) return@rememberLauncherForActivityResult
        scope.launch {
            val left = composer.photoLimit - composer.photos.size
            val picked = withContext(Dispatchers.IO) { uris.take(maxOf(0, left)).mapNotNull { ImageScaler.load(context, it) }.map { AttachedPhoto(it) } }
            composer.photos = (composer.photos + picked).take(composer.photoLimit)
            if (picked.isNotEmpty()) appended++
            logInfo(Tag.SHARE, "Photos attached: ${composer.photos.size}")
        }
    }
    val stickers by produceState(emptyList<Sticker>()) { value = Stickers.load(context) }
    val registered = config?.isRegistered == true
    val isSelf = composer.isSelf
    val isMyself = composer.isMyself
    val canSend = recipient != null && registered && state != SendState.Sending && (!isMyself || target != null)

    if (picking) {
        RecipientPicker(
            region = machine.region(),
            ownNumber = config?.number,
            people = people.map { it.recipient },
            recents = recents,
            onPick = {
                composer.recipient = it
                composer.target = null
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
                config?.number?.let { composer.recipient = Recipient(Recipient.MYSELF_NAME, it) }
                composer.target = t
                choosingDevice = false
            },
            onBack = { choosingDevice = false },
        )
        return
    }
    BackHandler(onBack = onDone)
    // A finger that draws to the edge must not close the view: back leaves DRAW first.
    BackHandler(enabled = board.drawing) { board.draw(false) }
    BackHandler(enabled = choosingSticker) { choosingSticker = false }

    fun send() {
        board.draw(false)
        if (onSend != null && !composer.printsHere) onSend() else composer.sendHere()
    }

    Box(Modifier.fillMaxSize().carries(lift)) {
        Column(Modifier.fillMaxSize().background(MaterialTheme.colorScheme.background).safeDrawingPadding()) {
            val sent = state is SendState.Sent || state is SendState.Printed
            SheetBar(
                title = "FAX",
                leading = if (sent) null else "CANCEL" to onDone,
                trailing = if (sent) "DONE" to onDone else "SEND" to { send() },
                trailingEnabled = sent || canSend,
            )
            Row(
                Modifier.fillMaxWidth().clickable { picking = true }.padding(horizontal = 16.dp, vertical = 12.dp),
                horizontalArrangement = Arrangement.SpaceBetween,
            ) {
                Text("TO", color = MaterialTheme.colorScheme.secondary)
                val r = recipient
                val t = target
                if (r != null && isMyself) {
                    val me = Recipient.MYSELF_NAME.uppercase()
                    Text(if (t != null) "$me: ${t.label}" else "$me: CHOOSE", maxLines = 1)
                } else if (r != null) {
                    Text(
                        SentRecipient.display(r.name, r.number), maxLines = 1, overflow = TextOverflow.Ellipsis,
                        textAlign = TextAlign.End, modifier = Modifier.weight(1f).padding(start = 16.dp),
                    )
                } else {
                    Text("CHOOSE", fontWeight = FontWeight.SemiBold)
                }
            }
            HorizontalDivider()
            if (attached != null) {
                val changes = state == SendState.Editing || state is SendState.Failed
                Text(
                    if (covered) "REMOVE COVER" else "ADD COVER",
                    fontWeight = FontWeight.SemiBold,
                    color = if (changes) MaterialTheme.colorScheme.onBackground else MaterialTheme.colorScheme.secondary,
                    modifier = Modifier.fillMaxWidth().clickable(enabled = changes, role = Role.Button) {
                        board.draw(false)
                        choosingSticker = false
                        composer.covered = !covered
                    }.padding(horizontal = 16.dp, vertical = 14.dp),
                )
                HorizontalDivider()
            }
            val edit = SheetEdit(
                re = composer.re,
                onRe = { composer.re = it },
                message = composer.typed,
                onMessage = { composer.typed = it },
                shared = content.message,
                photos = photos,
                dithers = dithers,
                checks = composer.checks,
                onChecks = { composer.checks = it },
                onTo = { picking = true },
                onPhoto = { previewing = it },
                onCropPhoto = { cropping = it },
                onRemovePhoto = { index ->
                    composer.photos = photos.filterIndexed { i, _ -> i != index }
                    dithers.keep(composer.photos.map { it.image })
                },
                appended = appended,
                enabled = state == SendState.Editing || state is SendState.Failed,
                board = board,
                frame = frame,
                canMark = composer.canMark,
            )
            // The sheet takes the room between the bars, and gives it up to the keyboard.
            if (attached != null && !covered) {
                AttachedSheet(attached, CoverInput.of(recipient, config), isSelf, dots, Modifier.weight(1f))
            } else if (isSelf) {
                BareSheet(edit, dots, Modifier.weight(1f), attached?.let { CoverInput.of(recipient, config, attached = it) })
            } else {
                CoverPager(
                    pager = formPager,
                    form = composer.form,
                    onForm = { composer.form = it },
                    input = CoverInput.of(recipient, config, composer.checks, attached),
                    edit = edit,
                    dots = dots,
                    modifier = Modifier.weight(1f),
                )
            }
            previewing?.let { index ->
                photos.getOrNull(index)?.let { photo ->
                    PhotoPreview(
                        photo,
                        index,
                        dithers,
                        dots,
                        onChoice = { choice ->
                            composer.photos = photos.mapIndexed { i, p -> if (i == index) p.copy(dither = choice) else p }
                        },
                        onCrop = { cropping = index },
                    ) { previewing = null }
                }
            }
            // Over the preview when opened from it: DONE there redraws the preview from the crop.
            cropping?.let { index ->
                photos.getOrNull(index)?.let { photo ->
                    PhotoCropScreen(
                        photo.source,
                        photo.crop,
                        index,
                        onDone = { crop ->
                            composer.photos = photos.mapIndexed { i, p -> if (i == index) p.cropped(crop) else p }
                            dithers.keep(composer.photos.map { it.image })
                            logInfo(Tag.SHARE, "Photo ${index + 1} cropped ${crop.ratio.label}")
                            cropping = null
                        },
                        onCancel = { cropping = null },
                    )
                }
            }
            if (!registered) {
                Notice("THIS MACHINE IS NOT SET UP. OPEN FACSIMILE FIRST.")
            }
            when (val s = state) {
                SendState.Editing -> Unit
                SendState.Sending -> Row(Modifier.padding(horizontal = 16.dp, vertical = 12.dp), verticalAlignment = Alignment.CenterVertically) {
                    CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp)
                    Spacer(Modifier.size(12.dp))
                    Text(if (composer.printsHere) "PRINTING" else "TRANSMITTING")
                }
                is SendState.Sent -> Notice(if (s.ref.isEmpty()) "SENT" else "SENT. REF ${s.ref}")
                SendState.Printed -> Notice(if (target == SelfTarget.OnScreen) "PRINTED ON SCREEN" else "PRINTED")
                is SendState.Failed -> Notice(s.message)
            }
            // Nothing to add to a locked fax with no cover.
            if (attached != null && !covered) return@Column
            HorizontalDivider()
            // The bar under the sheet: what goes on it, then the forms. It takes a second line where one is too narrow.
            FlowRow(Modifier.fillMaxWidth(), itemVerticalAlignment = Alignment.CenterVertically) {
                @Composable
                fun tool(item: BarItem, tool: MarksBoard.Tool) = BarButton(item.label, icon = item.icon, selected = board.tool == tool) { board.choose(tool) }
                for (item in BarItem.shown(board.drawing, stickers.isNotEmpty(), composer.canUndo)) when (item) {
                    BarItem.PHOTOS -> BarButton(if (photos.isEmpty()) item.label else "ADD MORE PHOTOS", enabled = edit.enabled && photos.size < composer.photoLimit) {
                        photoPicker.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly))
                    }
                    BarItem.DRAW -> BarButton(item.label, enabled = edit.enabled && composer.canMark) {
                        choosingSticker = false
                        board.draw(true)
                    }
                    BarItem.STICKERS -> BarButton(item.label, enabled = edit.enabled && composer.canMark) {
                        focus.clearFocus()
                        choosingSticker = true
                    }
                    BarItem.THIN -> tool(item, MarksBoard.Tool.THIN)
                    BarItem.THICK -> tool(item, MarksBoard.Tool.THICK)
                    BarItem.WHITEOUT -> tool(item, MarksBoard.Tool.WHITEOUT)
                    BarItem.UNDO -> BarButton(item.label, icon = item.icon, enabled = edit.enabled && composer.canUndo) { board.undo() }
                    BarItem.DONE -> {
                        Spacer(Modifier.weight(1f))
                        BarButton(item.label, icon = item.icon) { board.draw(false) }
                    }
                }
                // The page shown is the form, so a tap moves the pager and the form follows.
                if (!isSelf && !board.drawing) {
                    FormIndicator(composer.form, forms, onPage = { page -> formScope.launch { formPager.animateScrollToPage(page) } }, modifier = Modifier.weight(1f))
                }
            }
        }
        if (choosingSticker) {
            StickerDrawer(
                stickers,
                lift,
                onPick = {
                    board.place(it, frame.middle)
                    choosingSticker = false
                },
                onClose = { choosingSticker = false },
            )
        }
    }
}

/** A word in the bar under the sheet, or its [icon]. [selected] is whether a tool is the one in use; null for what is no tool. */
@Composable
private fun BarButton(label: String, enabled: Boolean = true, selected: Boolean? = null, @DrawableRes icon: Int? = null, onClick: () -> Unit) {
    val ink = MaterialTheme.colorScheme.onBackground
    val action = if (selected != null) Modifier.selectable(selected, role = Role.RadioButton, onClick = onClick)
    else Modifier.clickable(enabled = enabled, role = Role.Button, onClick = onClick)
    val color = when {
        selected == true -> MaterialTheme.colorScheme.background
        enabled -> ink
        else -> MaterialTheme.colorScheme.secondary
    }
    val ground = Modifier.background(if (selected == true) ink else Color.Transparent)
    if (icon != null) {
        Box(action.size(48.dp), contentAlignment = Alignment.Center) {
            Icon(painterResource(icon), contentDescription = label, tint = color, modifier = ground.padding(8.dp).size(24.dp))
        }
        return
    }
    Box(action.heightIn(min = 48.dp).padding(horizontal = 8.dp), contentAlignment = Alignment.Center) {
        Text(label, fontWeight = FontWeight.SemiBold, maxLines = 1, color = color, modifier = ground.padding(horizontal = 8.dp, vertical = 6.dp))
    }
}

/**
 * One photo full width, dithered [dots] wide as the sheet shows it, each dot sharp.
 * Swiping sideways goes through the methods; the page shown is the photo's
 * method. AUTO LEVELS and HIGH CONTRAST under it apply to
 * this photo, on every page.
 */
@Composable
private fun PhotoPreview(photo: AttachedPhoto, index: Int, cache: DitherCache, dots: Int, onChoice: (Dither.Choice) -> Unit, onCrop: () -> Unit, onDone: () -> Unit) {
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
    Dialog(onDismissRequest = onDone, properties = DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false)) {
        SystemBars(lightTop = true)
        Column(Modifier.fillMaxSize().background(MaterialTheme.colorScheme.background).statusBarsPadding().navigationBarsPadding()) {
            Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                Text("PHOTO ${index + 1}", fontWeight = FontWeight.SemiBold, modifier = Modifier.weight(1f))
                Text("CROP", fontWeight = FontWeight.SemiBold, modifier = Modifier.clickable(onClick = onCrop).padding(12.dp))
                Text("DONE", fontWeight = FontWeight.SemiBold, modifier = Modifier.clickable(onClick = onDone).padding(12.dp))
            }
            HorizontalPager(pager, Modifier.fillMaxWidth().weight(1f), beyondViewportPageCount = 1, key = { methods[it].wire }) { page ->
                val method = methods[page]
                val choice = photo.dither.copy(method = method)
                val dithered by produceState<ImageBitmap?>(null, photo.image, choice, dots) {
                    value = cache.get(photo.image, choice, dots)
                }
                Column(Modifier.fillMaxSize()) {
                    Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                        Text(method.label, fontWeight = FontWeight.SemiBold, modifier = Modifier.weight(1f))
                        Text("${page + 1}/${methods.size}", color = MaterialTheme.colorScheme.secondary)
                    }
                    Column(Modifier.fillMaxWidth().weight(1f).background(Color.White).verticalScroll(rememberScrollState())) {
                        val bitmap = dithered
                        if (bitmap != null) {
                            BoxWithConstraints(Modifier.fillMaxWidth()) {
                                val fit = DotFit(bitmap.width, constraints.maxWidth)
                                Image(
                                    bitmap,
                                    contentDescription = "PHOTO ${index + 1} IN BLACK AND WHITE, ${method.label}",
                                    contentScale = ContentScale.FillBounds,
                                    filterQuality = FilterQuality.Low,
                                    modifier = Modifier.fillMaxWidth().heightPx(fit.px(bitmap.height)),
                                )
                            }
                        } else {
                            CircularProgressIndicator(Modifier.padding(24.dp).align(Alignment.CenterHorizontally))
                        }
                    }
                }
            }
            val d = photo.dither
            OptionSwitch("AUTO LEVELS", d.levels) { onChoice(d.copy(levels = it)) }
            OptionSwitch("HIGH CONTRAST", d.contrast) { onChoice(d.copy(contrast = it)) }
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
