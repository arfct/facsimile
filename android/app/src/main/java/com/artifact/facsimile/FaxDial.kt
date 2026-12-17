package com.artifact.facsimile

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioTrack
import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.exp
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.sin

/**
 * The number dialled as DTMF, made on the phone: a port of softDial and
 * dialTones in tools/fax-line/fax.js, same timing and level. Each digit is
 * 60 ms, 42 ms of its two tones and an 18 ms gap, the tones gliding over 12 ms
 * into the next digit's; a run of anything else (a space, a dash) is a 30 ms
 * pause. tools/fax-line/bake.mjs prints the values FaxDialTest expects.
 */
object FaxDial {
    const val SAMPLE_RATE = 48_000
    private const val PER_DIGIT = 0.06
    private const val GAP = 0.018
    private const val GLIDE_MS = 12.0
    private const val LEVEL = 0.32 * 0.9

    private val rows = doubleArrayOf(697.0, 770.0, 852.0, 941.0)
    private val cols = doubleArrayOf(1209.0, 1336.0, 1477.0, 1633.0)
    private val keys = listOf("123A", "456B", "789C", "*0#D")

    private class Step(val dur: Double, val lo: Double, val hi: Double, val tone: Boolean)

    /** Mono samples at 48 kHz; empty when [number] has no digits. */
    fun tones(number: String): FloatArray {
        val steps = ArrayList<Step>()
        for (c in number) {
            val r = keys.indexOfFirst { c in it }
            if (r >= 0) {
                steps.add(Step(PER_DIGIT, rows[r], cols[keys[r].indexOf(c)], true))
            } else if (steps.isNotEmpty() && steps.last().tone) {
                steps.add(Step(PER_DIGIT / 2, 0.0, 0.0, false))
            }
        }
        while (steps.isNotEmpty() && !steps.last().tone) steps.removeAt(steps.size - 1)
        val total = steps.sumOf { it.dur }
        val n = (total * SAMPLE_RATE).roundToInt()
        if (n <= 0) return FloatArray(0)
        val out = FloatArray(n)
        val a = 1 - exp(-1 / ((GLIDE_MS / 1000) * SAMPLE_RATE))
        val e = 1 - exp(-1 / (0.003 * SAMPLE_RATE))
        var lo = steps[0].lo
        var hi = steps[0].hi
        var pl = 0.0
        var ph = 0.0
        var env = 0.0
        var s0 = 0.0
        var k = 0
        for (i in 0 until n) {
            val t = i.toDouble() / SAMPLE_RATE
            while (k < steps.size - 1 && t >= s0 + steps[k].dur) s0 += steps[k++].dur
            val st = steps[k]
            if (st.tone) {
                lo += a * (st.lo - lo)
                hi += a * (st.hi - hi)
            }
            val on = st.tone && (k == steps.size - 1 || t - s0 < st.dur - GAP)
            env += e * ((if (on) 1.0 else 0.0) - env)
            pl += 2 * PI * lo / SAMPLE_RATE
            ph += 2 * PI * hi / SAMPLE_RATE
            out[i] = (LEVEL * env * (0.45 * sin(pl) + 0.55 * sin(ph))).toFloat()
        }
        // 15 ms raised-cosine fade at both ends, as ramp() does.
        val m = min(SAMPLE_RATE * 15 / 1000, n shr 1)
        for (i in 0 until m) {
            val w = (0.5 - 0.5 * cos(PI * i / m)).toFloat()
            out[i] *= w
            out[n - 1 - i] *= w
        }
        return out
    }
}

/**
 * The send sound: the number dialled on the phone, a pause, then the baked
 * handshake, flyby and pop (sounds/fax-send.wav), played as one buffer at a
 * quarter of the current volume, and only when the ringer is on normal, as
 * PrinterSounds does. The receive sound is PrinterSounds'.
 */
object FaxLineSound {
    /** Both fax line sounds play at this share of the current volume. */
    const val VOLUME = 0.25f

    /** Silence between the last digit and fax-send.wav, which starts with a
     *  50 ms lead-in of its own: ICONIC.dialPause in fax.js is 220 ms. */
    private const val PAUSE = 0.17

    private var track: AudioTrack? = null

    /** Dials [number] as written, then the handshake. A number with no
     *  digits, such as an email address, plays the handshake alone. */
    fun send(context: Context, number: String) {
        val audio = context.getSystemService(AudioManager::class.java)
        if (audio?.ringerMode != AudioManager.RINGER_MODE_NORMAL) return
        val baked = runCatching { context.assets.open("sounds/fax-send.wav").use { WavInfo.pcm(it.readBytes()) } }
            .getOrNull()
        if (baked == null) {
            logError(Tag.SHARE, "Sound fax-send.wav missing")
            return
        }
        val dial = FaxDial.tones(number)
        val gap = if (dial.isEmpty()) 0 else (PAUSE * FaxDial.SAMPLE_RATE).toInt()
        val frames = dial.size + gap + baked.size / 2
        val pcm = ShortArray(frames * 2)
        for (i in dial.indices) {
            val s = (dial[i].coerceIn(-1f, 1f) * 32767f).roundToInt().toShort()
            pcm[2 * i] = s
            pcm[2 * i + 1] = s
        }
        baked.copyInto(pcm, (dial.size + gap) * 2)
        stop()
        runCatching {
            val t = AudioTrack.Builder()
                .setAudioAttributes(
                    AudioAttributes.Builder()
                        .setUsage(AudioAttributes.USAGE_ASSISTANCE_SONIFICATION)
                        .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                        .build(),
                )
                .setAudioFormat(
                    AudioFormat.Builder()
                        .setSampleRate(FaxDial.SAMPLE_RATE)
                        .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                        .setChannelMask(AudioFormat.CHANNEL_OUT_STEREO)
                        .build(),
                )
                .setTransferMode(AudioTrack.MODE_STATIC)
                .setBufferSizeInBytes(pcm.size * 2)
                .build()
            t.write(pcm, 0, pcm.size)
            t.setVolume(VOLUME)
            t.play()
            track = t
        }.onFailure { logError(Tag.SHARE, "Send sound: ${it.message}") }
    }

    fun stop() {
        track?.run { runCatching { stop() }; release() }
        track = null
    }
}
