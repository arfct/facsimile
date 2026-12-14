package com.artifact.facsimile

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.platform.LocalContext

/**
 * Android 17's local network protection: an app that targets API 37 reaches
 * nothing on the Wi-Fi network (TCP, UDP, `.local` names) without the
 * ACCESS_LOCAL_NETWORK runtime permission, in the Nearby devices group.
 * Network printers (TCP 9100) and the e-reader need it. An upgrade does not
 * carry it over from Bluetooth's grants in the same group (seen on a razr:
 * BLUETOOTH_SCAN and _CONNECT granted, ACCESS_LOCAL_NETWORK not), so it is
 * asked for where the app first reaches the network.
 * docs/plans/2026-12-13-network-printers.md, docs/plans/2026-12-13-crosspoint.md.
 */
object LocalNetwork {
    /** Null below Android 17, where INTERNET covers the local network. */
    val PERMISSION: String? = if (Build.VERSION.SDK_INT >= 37) Manifest.permission.ACCESS_LOCAL_NETWORK else null

    /** What a sheet says when the permission is refused. */
    const val DENIED = "NO ACCESS TO THE LOCAL NETWORK. ALLOW NEARBY DEVICES FOR FACSIMILE IN SETTINGS."

    fun isGranted(context: Context): Boolean =
        PERMISSION == null || context.checkSelfPermission(PERMISSION) == PackageManager.PERMISSION_GRANTED

    /** This phone itself (a stand-in printer through `adb reverse`), which needs no permission. */
    fun isLoopback(host: String): Boolean = host == "localhost" || host == "::1" || host.startsWith("127.")

    /** The app's page in Settings, where Nearby devices is turned on after a refusal. */
    fun settingsIntent(context: Context): Intent =
        Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", context.packageName, null))
}

/** Asks for local network access before [run]s that need it; [denied] once refused. */
class LocalNetworkAccess internal constructor(private val context: Context) {
    var denied by mutableStateOf(false)
        internal set
    internal var pending: (() -> Unit)? = null
    internal var launch: (String) -> Unit = {}

    val isGranted: Boolean get() = LocalNetwork.isGranted(context)

    /** Runs [block] now when allowed, else after the system prompt says yes. */
    fun run(block: () -> Unit) {
        val permission = LocalNetwork.PERMISSION
        if (permission == null || isGranted) {
            denied = false
            block()
        } else {
            pending = block
            launch(permission)
        }
    }

    internal fun answered(ok: Boolean) {
        val then = pending
        pending = null
        denied = !ok
        logInfo(Tag.PRINTER, "Local network access ${if (ok) "allowed" else "refused"}")
        if (ok) then?.invoke()
    }

    fun openSettings() = context.startActivity(LocalNetwork.settingsIntent(context))
}

@Composable
fun rememberLocalNetworkAccess(): LocalNetworkAccess {
    val context = LocalContext.current
    val access = remember { LocalNetworkAccess(context) }
    val launcher = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { access.answered(it) }
    access.launch = { launcher.launch(it) }
    return access
}
