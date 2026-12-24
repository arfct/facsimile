package com.artifact.facsimile

import android.Manifest
import android.app.Activity
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.media.AudioAttributes
import android.net.Uri
import android.os.Build
import android.provider.Settings
import com.google.firebase.FirebaseApp
import com.google.firebase.messaging.FirebaseMessaging
import com.google.firebase.messaging.FirebaseMessagingService
import com.google.firebase.messaging.RemoteMessage
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch

/**
 * Push from the server: this install's FCM token, registered for the claimed
 * machine with `PUT /v1/machines/:id/push` and removed with `DELETE` when the
 * machine goes. docs/plans/2026-12-14-push.md, decisions 2, 4 and 12.
 *
 * Push is off when there is no Firebase project in the build (no
 * `app/google-services.json`, so no FirebaseApp): every Firebase call is
 * behind [isOn].
 */
object Push {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    fun isOn(context: Context): Boolean =
        runCatching { FirebaseApp.getApps(context.applicationContext).isNotEmpty() }.getOrDefault(false)

    /** Gets this install's token and sends it for the claimed machine. Called at launch and after a claim. */
    fun register(context: Context) {
        val app = context.applicationContext
        if (!isOn(app)) {
            logInfo(Tag.PUSH, "Push is off: no Firebase project in this build")
            return
        }
        if (Machine.get(app).needsSetup) return
        runCatching {
            FirebaseMessaging.getInstance().token.addOnCompleteListener { task ->
                val token = if (task.isSuccessful) task.result else null
                if (token.isNullOrBlank()) logError(Tag.PUSH, "No push token: ${task.exception?.message}")
                else send(app, token)
            }
        }.onFailure { logError(Tag.PUSH, "Could not ask for the push token: ${it.message}") }
    }

    /** Sends [token] for the claimed machine, if there is one. */
    fun send(context: Context, token: String) {
        val config = Machine.get(context).config.value?.takeIf { it.isRegistered } ?: return
        val id = config.machineId ?: return
        scope.launch {
            try {
                ApiClient(config.server, config.token).putPushToken(id, token)
                logInfo(Tag.PUSH, "Registered the push token for $id")
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                logError(Tag.PUSH, "Could not register the push token: ${e.message}")
            }
        }
    }

    /** Removes [config]'s push token on the server, with its machine token. Never throws. */
    suspend fun unregister(context: Context, config: MachineConfig) {
        if (!isOn(context)) return
        val id = config.machineId ?: return
        try {
            ApiClient(config.server, config.token).deletePushToken(id)
            logInfo(Tag.PUSH, "Removed the push token for $id")
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            logError(Tag.PUSH, "Could not remove the push token: ${e.message}")
        }
    }

    /** [unregister] for a caller that cannot wait: [config] holds the machine token, so it may be cleared after. */
    fun unregisterLater(context: Context, config: MachineConfig) {
        val app = context.applicationContext
        scope.launch { unregister(app, config) }
    }
}

/**
 * The server's data message, `{ "kind": "fax" }` at high priority, wakes the
 * app: [PrintService] fetches what came, prints it and posts the notification.
 * A high-priority message lets the app start that foreground service from the
 * background for a short while. When the service cannot start (no printer, or
 * Bluetooth off) an expedited [PollWorker] fetches and notifies instead. The
 * handler itself only hands the work on: FCM gives it about 10 seconds.
 */
class FaxMessagingService : FirebaseMessagingService() {
    override fun onNewToken(token: String) {
        Push.send(this, token)
    }

    override fun onMessageReceived(message: RemoteMessage) {
        if (!BackgroundPrinting.isFaxPush(message.data)) return
        val machine = Machine.get(this)
        if (machine.needsSetup) return
        if (machine.isPolling) {
            logInfo(Tag.PUSH, "Push: the app is polling; nothing to do")
            return
        }
        logInfo(Tag.PUSH, "Push: a fax, priority ${message.priority} (sent ${message.originalPriority})")
        if (PrintService.start(this, push = true)) return
        PollWorker.runNow(this)
    }
}

/**
 * The notification that faxes came while the app was closed: channel `fax-line`, one at a time,
 * replaced. The channel's sound is the fax line's receive sound at a quarter level (raw/fax_notify,
 * from tools/fax-line/bake.mjs). A channel's sound is fixed when it is made, so the older
 * `faxes` channel, with the default sound, is deleted.
 */
object FaxNotifications {
    // 4201 is the print's and 4202 the send's (FaxProgressNotifications).
    private const val ID = 4203
    private const val CHANNEL = "fax-line"
    private const val OLD_CHANNEL = "faxes"
    private const val ASKED = "notifications_asked"

    private const val NAMED = "named"
    private const val WANTED = "notifications"

    private val _on = MutableStateFlow(false)
    /** Whether the NOTIFICATIONS switch shows on: wanted, and allowed by the system. */
    val on: StateFlow<Boolean> = _on.asStateFlow()
    private val _blocked = MutableStateFlow(false)
    /** The system does not allow them, and only its settings can. */
    val blocked: StateFlow<Boolean> = _blocked.asStateFlow()

    private fun isWanted(context: Context) = prefs(context).getBoolean(WANTED, true)

    private fun channelOff(context: Context): Boolean =
        context.getSystemService(NotificationManager::class.java).getNotificationChannel(CHANNEL)?.importance == NotificationManager.IMPORTANCE_NONE

    private fun isAllowed(context: Context): Boolean =
        context.getSystemService(NotificationManager::class.java).areNotificationsEnabled() && !channelOff(context)

    /** Whether the system would still show its question (Android 13 and later): not asked yet, or refused once. */
    private fun canAsk(activity: Activity): Boolean =
        Build.VERSION.SDK_INT >= 33 &&
            activity.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED &&
            (!prefs(activity).getBoolean(ASKED, false) || activity.shouldShowRequestPermissionRationale(Manifest.permission.POST_NOTIFICATIONS))

    /** Reads what the system allows: on each return to the app, since it changes in Settings. */
    fun refreshSwitch(activity: Activity) {
        val allowed = isAllowed(activity)
        _on.value = isWanted(activity) && allowed
        _blocked.value = !allowed && !canAsk(activity)
    }

    /**
     * The NOTIFICATIONS switch. On, it asks with [request], or opens the system's settings when
     * the question is spent or the channel is off. Off, faxes still come and print.
     */
    fun setOn(activity: Activity, on: Boolean, request: (String) -> Unit) {
        prefs(activity).edit().putBoolean(WANTED, on).apply()
        when (BackgroundPrinting.turningOn(on, isAllowed(activity), canAsk(activity))) {
            BackgroundPrinting.Step.NONE -> Unit
            BackgroundPrinting.Step.ASK -> {
                prefs(activity).edit().putBoolean(ASKED, true).apply()
                request(Manifest.permission.POST_NOTIFICATIONS)
            }
            BackgroundPrinting.Step.OPEN_SETTINGS -> activity.startActivity(settingsIntent(activity))
        }
        refreshSwitch(activity)
    }

    /** The app's notification settings, or the FAXES channel's when only it is off. */
    private fun settingsIntent(context: Context): Intent {
        val appOn = context.getSystemService(NotificationManager::class.java).areNotificationsEnabled()
        val intent = if (appOn && channelOff(context)) {
            Intent(Settings.ACTION_CHANNEL_NOTIFICATION_SETTINGS).putExtra(Settings.EXTRA_CHANNEL_ID, CHANNEL)
        } else {
            Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
        }
        return intent.putExtra(Settings.EXTRA_APP_PACKAGE, context.packageName)
    }

    /**
     * Posts the notification for the faxes of [received] still unprinted, oldest first, unless the
     * app is in the foreground or may not notify. Nothing is posted when they all printed.
     */
    fun post(context: Context, received: List<SavedFax>) {
        if (!isWanted(context)) return
        val printer = Printer.get(context)
        val unprinted = BackgroundPrinting.unprinted(received.map { it.id }, printer.waitingIds(), printer.hasEnabled).toSet()
        val received = received.filter { it.id in unprinted }
        val foreground = Machine.get(context).isPolling
        if (!BackgroundPrinting.shouldNotify(received.size, foreground)) return
        val body = BackgroundPrinting.notificationBody(received.map { it.from }) ?: return
        if (Build.VERSION.SDK_INT >= 33 &&
            context.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
        ) {
            logInfo(Tag.PUSH, "Notifications are not allowed; ${received.size} faxes came")
            return
        }
        runCatching { context.getSystemService(NotificationManager::class.java).notify(ID, build(context, body)) }
            .onSuccess { prefs(context).edit().putStringSet(NAMED, received.map { it.id }.toSet()).apply() }
            .onFailure { logError(Tag.PUSH, "Could not post the notification: ${it.message}") }
    }

    /** Takes the notification down once every fax it named has printed (after a print, on any path). */
    fun refresh(context: Context) {
        val named = prefs(context).getStringSet(NAMED, null)?.toSet().orEmpty()
        if (named.isEmpty()) return
        val printer = Printer.get(context)
        if (BackgroundPrinting.stillUnprinted(named, printer.waitingIds(), printer.hasEnabled)) return
        prefs(context).edit().remove(NAMED).apply()
        runCatching { context.getSystemService(NotificationManager::class.java).cancel(ID) }
        logInfo(Tag.PUSH, "Removed the notification: ${named.size} faxes printed")
    }

    private fun prefs(context: Context) = context.getSharedPreferences("push", Context.MODE_PRIVATE)

    private fun build(context: Context, body: String): Notification {
        val manager = context.getSystemService(NotificationManager::class.java)
        if (manager.getNotificationChannel(CHANNEL) == null) {
            manager.deleteNotificationChannel(OLD_CHANNEL)
            val channel = NotificationChannel(CHANNEL, "FAXES", NotificationManager.IMPORTANCE_DEFAULT)
            channel.setSound(
                Uri.parse("android.resource://${context.packageName}/${R.raw.fax_notify}"),
                AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_NOTIFICATION)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                    .build(),
            )
            manager.createNotificationChannel(channel)
        }
        val open = PendingIntent.getActivity(
            context, 1,
            Intent(context, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        return Notification.Builder(context, CHANNEL)
            .setSmallIcon(R.drawable.ic_launcher_foreground)
            .setContentTitle("INCOMING FAX")
            .setContentText(body)
            .setContentIntent(open)
            .setAutoCancel(true)
            .setCategory(Notification.CATEGORY_MESSAGE)
            .build()
    }

    /**
     * On Android 13 and later, asks once, after the machine is claimed, to allow notifications
     * (decision 10): [request] launches the permission request it is given.
     */
    fun askOnce(context: Context, request: (String) -> Unit) {
        if (Build.VERSION.SDK_INT < 33 || !isWanted(context)) return
        if (context.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED) return
        val prefs = context.getSharedPreferences("push", Context.MODE_PRIVATE)
        if (prefs.getBoolean(ASKED, false)) return
        prefs.edit().putBoolean(ASKED, true).apply()
        request(Manifest.permission.POST_NOTIFICATIONS)
    }
}
