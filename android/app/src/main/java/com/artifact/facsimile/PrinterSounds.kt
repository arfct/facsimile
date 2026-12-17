package com.artifact.facsimile

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioManager
import android.media.SoundPool

/**
 * The receive sound (fax-receive.wav, from tools/fax-line/bake.mjs, at
 * FaxLineSound.VOLUME, a quarter of the current volume), then the motor loop
 * and the cut, from tools/sounds.py (the WAVs are copied into assets/sounds
 * at build time). They play as sonification and
 * only when the ringer is on normal: silent and vibrate keep the printer quiet.
 */
class PrinterSounds private constructor(context: Context) {
    private val audio = context.getSystemService(AudioManager::class.java)
    private val pool = SoundPool.Builder()
        .setMaxStreams(3)
        .setAudioAttributes(
            AudioAttributes.Builder()
                .setUsage(AudioAttributes.USAGE_ASSISTANCE_SONIFICATION)
                .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                .build(),
        )
        .build()
    private val ids = HashMap<String, Int>()
    private var motorStream = 0

    /** The receive sound's length, so the feed starts as it lands. */
    val handshakeMs: Long

    init {
        val assets = context.assets
        for (name in listOf("fax-receive", "motor", "cut")) {
            runCatching { assets.openFd("sounds/$name.wav").use { ids[name] = pool.load(it, 1) } }
                .onFailure { logError(Tag.DEBUG, "Sound $name.wav missing: ${it.message}") }
        }
        handshakeMs = runCatching { assets.open("sounds/fax-receive.wav").use { WavInfo.durationMs(it.readBytes()) } }
            .getOrNull() ?: 2_770L
    }

    private val audible: Boolean get() = audio?.ringerMode == AudioManager.RINGER_MODE_NORMAL

    fun handshake() = play("fax-receive", FaxLineSound.VOLUME)

    fun startMotor() {
        if (!audible) return
        ids["motor"]?.let { motorStream = pool.play(it, 0.6f, 0.6f, 1, -1, 1f) }
    }

    fun stopMotor() {
        if (motorStream != 0) pool.stop(motorStream)
        motorStream = 0
    }

    fun cut() {
        stopMotor()
        play("cut")
    }

    private fun play(name: String, volume: Float = 1f) {
        if (!audible) return
        ids[name]?.let { pool.play(it, volume, volume, 1, 0, 1f) }
    }

    companion object {
        @Volatile private var instance: PrinterSounds? = null

        fun get(context: Context): PrinterSounds = instance ?: synchronized(this) {
            instance ?: PrinterSounds(context.applicationContext).also { instance = it }
        }
    }
}

/** Reads a PCM WAV's duration from its header. */
object WavInfo {
    fun durationMs(bytes: ByteArray): Long? {
        fun le32(i: Int) = (bytes[i].toLong() and 0xFF) or ((bytes[i + 1].toLong() and 0xFF) shl 8) or
            ((bytes[i + 2].toLong() and 0xFF) shl 16) or ((bytes[i + 3].toLong() and 0xFF) shl 24)
        if (bytes.size < 12 || String(bytes, 0, 4) != "RIFF" || String(bytes, 8, 4) != "WAVE") return null
        var i = 12
        var byteRate = 0L
        while (i + 8 <= bytes.size) {
            val id = String(bytes, i, 4)
            val size = le32(i + 4)
            if (id == "fmt " && i + 16 <= bytes.size) byteRate = le32(i + 16)
            if (id == "data") return if (byteRate > 0) size * 1000 / byteRate else null
            i += 8 + size.toInt() + (size.toInt() and 1)
        }
        return null
    }

    /** The data chunk of a 16-bit PCM WAV as little-endian samples. */
    fun pcm(bytes: ByteArray): ShortArray? {
        fun le32(i: Int) = (bytes[i].toInt() and 0xFF) or ((bytes[i + 1].toInt() and 0xFF) shl 8) or
            ((bytes[i + 2].toInt() and 0xFF) shl 16) or ((bytes[i + 3].toInt() and 0xFF) shl 24)
        if (bytes.size < 12 || String(bytes, 0, 4) != "RIFF" || String(bytes, 8, 4) != "WAVE") return null
        var i = 12
        while (i + 8 <= bytes.size) {
            val size = le32(i + 4)
            if (String(bytes, i, 4) == "data") {
                val n = minOf(size, bytes.size - i - 8) / 2
                val buf = java.nio.ByteBuffer.wrap(bytes, i + 8, n * 2).order(java.nio.ByteOrder.LITTLE_ENDIAN)
                return ShortArray(n) { buf.short }
            }
            i += 8 + size + (size and 1)
        }
        return null
    }
}
