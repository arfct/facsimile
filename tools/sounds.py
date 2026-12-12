#!/usr/bin/env python3
"""Synthesise the iOS app's three sounds. Stdlib only, deterministic.

    python3 tools/sounds.py [out_dir]

Writes 16-bit mono 44.1 kHz WAV files (default ios/Facsimile/Sounds/):

    handshake.wav   modem-like tones when a fax arrives, about 1.8 s
    motor.wav       the printer's stepper motor, a seamless 1.0 s loop
    cut.wav         the cutter going through the paper, about 0.35 s

Every frequency in the motor loop completes a whole number of cycles in the
loop, and its noise is shaped by a periodic envelope, so the last sample runs
into the first without a click. Nobody has listened to these on a phone yet.
"""

import math
import os
import random
import struct
import sys
import wave

RATE = 44100


def write(path, samples):
    peak = max(1e-9, max(abs(s) for s in samples))
    # Normalise to -3 dBFS at the peak.
    gain = 0.707 / peak
    frames = b"".join(struct.pack("<h", int(round(max(-1.0, min(1.0, s * gain)) * 32767))) for s in samples)
    with wave.open(path, "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(RATE)
        w.writeframes(frames)


def env(i, n, attack, release):
    """A linear attack and release, in samples."""
    a = min(1.0, i / attack) if attack else 1.0
    r = min(1.0, (n - 1 - i) / release) if release else 1.0
    return max(0.0, min(a, r))


def lowpass(samples, cutoff):
    """One-pole low-pass, to take the edge off square-ish tones."""
    x = math.exp(-2 * math.pi * cutoff / RATE)
    out, y = [], 0.0
    for s in samples:
        y = (1 - x) * s + x * y
        out.append(y)
    return out


def handshake():
    """Calling tone, answer tone, then a warble of two-tone bursts, the way a
    fax machine sounds, but quieter at the top and with soft edges."""
    rng = random.Random(1843)
    out = []

    def tone(freqs, seconds, level=1.0, attack=0.01, release=0.02):
        n = int(seconds * RATE)
        phases = [0.0] * len(freqs)
        for i in range(n):
            e = env(i, n, attack * RATE, release * RATE) * level
            s = 0.0
            for k, f in enumerate(freqs):
                s += math.sin(phases[k])
                phases[k] += 2 * math.pi * f / RATE
            out.append(e * s / len(freqs))

    def gap(seconds):
        out.extend([0.0] * int(seconds * RATE))

    tone([1100], 0.30, 0.8)            # CNG, the calling tone
    gap(0.06)
    tone([1650], 0.40, 0.55, 0.03, 0.05)  # answer, lowered from 2100 Hz
    gap(0.05)
    # Training: frequency-shift bursts between 1300 and 1850 Hz.
    n = int(0.75 * RATE)
    phase, f = 0.0, 1300.0
    symbol = int(RATE / 300)
    for i in range(n):
        if i % symbol == 0:
            f = 1300.0 if rng.random() < 0.5 else 1850.0
        phase += 2 * math.pi * f / RATE
        out.append(0.5 * env(i, n, 0.02 * RATE, 0.08 * RATE) * math.sin(phase))
    gap(0.15)
    return lowpass(out, 3500)


def motor():
    """A stepper at 400 steps a second through a gear, under a hum. All parts
    repeat within one second."""
    n = RATE  # one second
    rng = random.Random(77)
    noise = [rng.uniform(-1, 1) for _ in range(n)]
    # Smooth the noise, wrapping round so it is periodic too.
    smooth = []
    y = 0.0
    for _ in range(2):  # second pass settles the wrap
        smooth = []
        for s in noise:
            y = 0.85 * y + 0.15 * s
            smooth.append(y)
    out = []
    steps = 400
    for i in range(n):
        t = i / RATE
        # Each step: a short decaying tick resonating at 2.4 kHz.
        pos = (i * steps / RATE) % 1.0
        tick = math.exp(-pos * 9) * math.sin(2 * math.pi * 2400 * t)
        hum = 0.35 * math.sin(2 * math.pi * 200 * t) + 0.2 * math.sin(2 * math.pi * 400 * t + 0.6)
        whine = 0.12 * math.sin(2 * math.pi * 1600 * t)
        grit = 0.25 * smooth[i] * (0.6 + 0.4 * math.sin(2 * math.pi * 20 * t))
        out.append(0.45 * tick + hum * 0.5 + whine + grit)
    return out


def cut():
    """A click, a quick scrape of noise as the blade crosses, a click back."""
    rng = random.Random(5)
    n = int(0.35 * RATE)
    out = []
    y = 0.0
    for i in range(n):
        t = i / RATE
        s = 0.0
        # Blade down at 0, scrape from 15 to 175 ms, blade back at 230 ms.
        for at, level in ((0.0, 1.0), (0.23, 0.7)):
            d = t - at
            if 0 <= d < 0.03:
                s += level * math.exp(-d * 180) * math.sin(2 * math.pi * 1900 * d)
        if 0.015 <= t < 0.175:
            d = (t - 0.015) / 0.16
            shape = math.sin(math.pi * d) ** 0.6
            y = 0.6 * y + 0.4 * rng.uniform(-1, 1)
            s += 0.55 * shape * y
        out.append(s)
    return lowpass(out, 6000)


def main():
    here = os.path.dirname(os.path.abspath(__file__))
    out_dir = sys.argv[1] if len(sys.argv) > 1 else os.path.join(here, "..", "ios", "Facsimile", "Sounds")
    os.makedirs(out_dir, exist_ok=True)
    for name, fn in (("handshake", handshake), ("motor", motor), ("cut", cut)):
        samples = fn()
        path = os.path.join(out_dir, name + ".wav")
        write(path, samples)
        rms = math.sqrt(sum(s * s for s in samples) / len(samples)) / max(abs(s) for s in samples) * 0.707
        print(f"{os.path.normpath(path)}  {len(samples) / RATE:.3f} s  rms {rms:.3f}")


if __name__ == "__main__":
    main()
