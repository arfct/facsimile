package com.artifact.facsimile

import android.os.Build

/** Where a new station registers, unless setup or a debug hook says otherwise. */
object Servers {
    /** https://facsimile.fyi, except a debug build on an emulator, which uses the host's dev server. */
    val default: String
        get() = if (BuildConfig.DEBUG && isEmulator) BuildConfig.EMULATOR_SERVER else BuildConfig.PUBLIC_SERVER

    val isEmulator: Boolean by lazy {
        Build.FINGERPRINT.startsWith("generic") ||
            Build.FINGERPRINT.contains("emulator") ||
            Build.HARDWARE == "ranchu" || Build.HARDWARE == "goldfish" ||
            Build.PRODUCT.startsWith("sdk") || Build.PRODUCT.contains("emulator") ||
            Build.MODEL.contains("Emulator") || Build.MODEL.contains("Android SDK built for")
    }
}
