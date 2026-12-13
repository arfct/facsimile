package com.artifact.facsimile

import android.app.Activity
import android.bluetooth.le.ScanFilter
import android.companion.AssociationInfo
import android.companion.AssociationRequest
import android.companion.BluetoothDeviceFilter
import android.companion.BluetoothLeDeviceFilter
import android.companion.CompanionDeviceManager
import android.companion.ObservingDevicePresenceRequest
import android.content.Context
import android.content.IntentSender
import android.content.pm.PackageManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import androidx.annotation.RequiresApi
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

/**
 * The saved printer as a companion device: associated with the app through
 * CompanionDeviceManager, so the system tells [PrinterCompanionService] when
 * it comes into range and the app may start a foreground service from the
 * background to print what is waiting. One association, the saved printer's.
 */
class PrinterCompanion private constructor(private val app: Context) {
    private val prefs = app.getSharedPreferences("companion", Context.MODE_PRIVATE)
    private val main = Handler(Looper.getMainLooper())

    private val cdm: CompanionDeviceManager?
        get() = app.getSystemService(CompanionDeviceManager::class.java)

    val isSupported: Boolean
        get() = cdm != null && app.packageManager.hasSystemFeature(PackageManager.FEATURE_COMPANION_DEVICE_SETUP)

    private val _associated = MutableStateFlow(false)
    /** Whether the saved printer is associated: background printing is on. */
    val associated: StateFlow<Boolean> = _associated.asStateFlow()

    /** The association id, from Android 13; -1 before. */
    val associationId: Int get() = prefs.getInt("id", -1)

    /** The address being associated while the system dialog is up. */
    private var pending: String? = null

    private fun associations(): List<BackgroundPrinting.Association> {
        val m = cdm ?: return emptyList()
        return runCatching {
            if (Build.VERSION.SDK_INT >= 33) {
                m.myAssociations.map { BackgroundPrinting.Association(it.id, it.deviceMacAddress?.toString()) }
            } else {
                @Suppress("DEPRECATION")
                m.associations.map { BackgroundPrinting.Association(-1, it) }
            }
        }.getOrElse {
            logError(Tag.PRINTER, "Could not list companion associations: ${it.message}")
            emptyList()
        }
    }

    fun isAssociated(address: String?): Boolean =
        address != null && BackgroundPrinting.associationFor(address, associations()) != null

    /** Reads the association again for [printer], and makes sure its presence is observed. */
    fun refresh(printer: SavedPrinter?) {
        val a = printer?.let { BackgroundPrinting.associationFor(it.address, associations()) }
        _associated.value = a != null
        if (a != null) {
            prefs.edit().putString("address", printer.address).putInt("id", a.id).apply()
            observe(printer.address, a.id)
        }
    }

    /**
     * Asks the system to associate [printer]: [launch] shows the system's
     * dialog (an IntentSender, started from the activity), whose result goes
     * to [onDialogResult]. [done] is called once, with whether it worked,
     * when the request fails before any dialog.
     */
    fun associate(printer: SavedPrinter, launch: (IntentSender) -> Unit, done: (Boolean) -> Unit) {
        val m = cdm
        if (m == null || !isSupported) {
            done(false)
            return
        }
        // One printer per phone: an association left from another printer goes.
        removeAll(BackgroundPrinting.stale(printer.address, associations()))
        if (isAssociated(printer.address)) {
            refresh(printer)
            done(true)
            return
        }
        val filter = when (printer.transport) {
            PrinterTransport.LE -> BluetoothLeDeviceFilter.Builder()
                .setScanFilter(ScanFilter.Builder().setDeviceAddress(printer.address).build())
                .build()
            PrinterTransport.CLASSIC -> BluetoothDeviceFilter.Builder().setAddress(printer.address).build()
        }
        val request = AssociationRequest.Builder().addDeviceFilter(filter).setSingleDevice(true).build()
        pending = printer.address
        val callback = object : CompanionDeviceManager.Callback() {
            // Android 13 and later.
            override fun onAssociationPending(intentSender: IntentSender) = launch(intentSender)

            // Android 12.
            @Deprecated("Android 12 only")
            override fun onDeviceFound(intentSender: IntentSender) = launch(intentSender)

            @RequiresApi(33)
            override fun onAssociationCreated(associationInfo: AssociationInfo) {
                adopt(associationInfo.id, associationInfo.deviceMacAddress?.toString() ?: printer.address)
            }

            override fun onFailure(error: CharSequence?) {
                logError(Tag.PRINTER, "Companion association failed: $error")
                pending = null
                done(false)
            }
        }
        runCatching { m.associate(request, callback, main) }.onFailure {
            logError(Tag.PRINTER, "Companion association could not start: ${it.message}")
            pending = null
            done(false)
        }
    }

    /** The system dialog's answer. Returns whether the printer is now associated. */
    fun onDialogResult(resultCode: Int, printer: SavedPrinter?): Boolean {
        val address = pending ?: printer?.address
        pending = null
        if (resultCode != Activity.RESULT_OK || address == null) {
            logInfo(Tag.PRINTER, "Companion association not made: result $resultCode")
            refresh(printer)
            return false
        }
        val a = BackgroundPrinting.associationFor(address, associations())
        if (a != null) adopt(a.id, address)
        // From Android 13 onAssociationCreated may come just after; it adopts the same association.
        return true
    }

    private fun adopt(id: Int, address: String) {
        prefs.edit().putString("address", address).putInt("id", id).apply()
        _associated.value = true
        logInfo(Tag.PRINTER, "Associated $address as a companion device ($id)")
        observe(address, id)
    }

    /** Asks the system to wake [PrinterCompanionService] when the printer appears. Repeating it is harmless. */
    private fun observe(address: String, id: Int) {
        val m = cdm ?: return
        runCatching {
            if (Build.VERSION.SDK_INT >= 36 && id >= 0) {
                m.startObservingDevicePresence(ObservingDevicePresenceRequest.Builder().setAssociationId(id).build())
            } else {
                @Suppress("DEPRECATION")
                m.startObservingDevicePresence(address)
            }
        }.onFailure { logError(Tag.PRINTER, "Could not observe the printer's presence: ${it.message}") }
    }

    /** Forgets every association: the printer was forgotten. */
    fun forget() {
        removeAll(associations())
        prefs.edit().clear().apply()
        _associated.value = false
    }

    private fun removeAll(list: List<BackgroundPrinting.Association>) {
        val m = cdm ?: return
        for (a in list) {
            runCatching {
                if (Build.VERSION.SDK_INT >= 36 && a.id >= 0) {
                    m.stopObservingDevicePresence(ObservingDevicePresenceRequest.Builder().setAssociationId(a.id).build())
                } else if (a.address != null) {
                    @Suppress("DEPRECATION")
                    m.stopObservingDevicePresence(a.address)
                }
            }
            runCatching {
                if (Build.VERSION.SDK_INT >= 33 && a.id >= 0) m.disassociate(a.id)
                else if (a.address != null) {
                    @Suppress("DEPRECATION")
                    m.disassociate(a.address)
                }
                logInfo(Tag.PRINTER, "Removed the companion association for ${a.address}")
            }.onFailure { logError(Tag.PRINTER, "Could not remove an association: ${it.message}") }
        }
    }

    /** The address for an association id, for presence events that carry only the id. */
    fun addressFor(id: Int): String? =
        associations().firstOrNull { it.id == id }?.address ?: prefs.getString("address", null)?.takeIf { associationId == id }

    companion object {
        @Volatile private var instance: PrinterCompanion? = null

        fun get(context: Context): PrinterCompanion = instance ?: synchronized(this) {
            instance ?: PrinterCompanion(context.applicationContext).also { instance = it }
        }
    }
}
