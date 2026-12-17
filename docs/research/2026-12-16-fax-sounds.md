# Fax line sounds

The synth in `tools/fax-line/` renders a Group 3 fax call from the numbers in the ITU-T recommendations, so the realistic render is the baseline that stylized versions are cut down from. This note lists where each number comes from and what the synth approximates.

## Sources

- ITU-T T.30 (Procedures for document facsimile transmission): CNG, CED, the 75 ms gap between messages, the 1 s flag preamble, frame control fields, TCF length (1.5 s), the identity fields (20 digits, last digit first).
- ITU-T V.21: channel 2 FSK at 300 bit/s, mark 1650 Hz, space 1850 Hz.
- ITU-T V.25: answer tone 2100 Hz with 180° phase reversals every 450 ms (ANSam/ANS-PR).
- ITU-T V.27ter, V.29, V.17: carriers, symbol rates, training sequences, scramblers.
- ITU-T Q.23 and Q.24: DTMF frequencies and timing.
- ITU-T E.180 supplement 2: dial tone and ringback per country.
- Reference recordings, Wikimedia Commons: [Faxhellorp.ogg](https://commons.wikimedia.org/wiki/File:Faxhellorp.ogg) (an answering machine's CED and CSI/DIS, repeated after the caller doesn't reply), [WWS_Laserfax.ogg](https://commons.wikimedia.org/wiki/File:WWS_Laserfax.ogg).

## What the realistic render contains

Sending: off-hook click, 350 + 440 Hz dial tone, DTMF at 100 ms on and 100 ms off, a 2 s post-dial delay, ringback at 440 + 480 Hz (2 s on, 4 s off), CNG at 1100 Hz (0.5 s every 3.5 s), the answer, CED or ANS-PR for 3 s, then CSI DIS, TSI DCS, TCF, CFR, the page, EOP, MCF and DCN.

Receiving: the machine's ringer, off hook, the caller's CNG, then the same T.30 exchange with the sides swapped.

The V.21 frames are real HDLC with a valid FCS. `node tools/fax-line/render.mjs` writes both scenes and demodulates every V.21 segment back to frames; all FCS checks pass.

Measured from Faxhellorp.ogg (Goertzel energy at 2100 Hz and at 1650/1850 Hz in 10 ms frames): CED to 2.54 s (the clip starts inside it), 90 ms of silence, CSI DIS from 2.63 to 4.85 s, silence to 7.93 s, then CSI DIS again to 10.15 s. The 3.08 s gap matches the T.30 T4 timeout of 3 s.

## Approximations

- DIS and DCS capability bits are representative, not taken from a specific machine. The FCS over them is correct.
- V.17 data skips the trellis encoder. The training sequence and the 128-point constellation are as specified; the encoder changes which point is sent, not the spectrum.
- The ringer (1000/1300 Hz swapped at 20 Hz) is a typical electronic ringer chip, not a measured one.
- Line hiss is white noise through a 300 to 3400 Hz filter. Real lines add hum, crosstalk and echo; none are modelled.

## Stylize controls

Pace shortens the waits (post-dial delay, ring gaps, the answer delay, V.21 preambles) without changing tones or frames. Band noise replaces the modem bursts with noise in the same band at the same level. Square waves, bit depth and sample-and-hold are there to hear how far the sound can go before it stops reading as a fax.

## Iconic versions

`renderIconic` in `fax.js` keeps the recognizable parts and drops the waits. Sending: the number dialled as DTMF at 60 ms a digit: 42 ms of tone, then an 18 ms gap, the tone pairs gliding over 12 ms (real diallers need 40 ms on and 40 ms off; the gap is shorter on purpose); dashes, spaces and other punctuation are silent half-digit pauses, and 220 ms of silence follows the last digit; then an 1100 Hz blip, 2100 Hz with one softened phase reversal, a V.21 burst carrying a real CSI frame, then the V.29 page signal as a source flying past the listener: Doppler (playback rate 1 / (1 + radial speed)), gain falling with distance, a low-pass corner falling with distance, and a pan to one side, ending in a pop. Receiving opens with the same handshake, then lands: the page signal approaches from that side, decelerating to a stop, so its pitch settles from Doppler-high to true, and ends on a touchdown thump. Both are stereo; at the defaults send is 3.74 s and receive 2.77 s.

## In the apps

Both apps play the iconic sounds at a quarter of the current volume (iOS `AVAudioPlayer.volume`, Android `AudioTrack.setVolume` and `SoundPool` volume, each relative to the system volume). Receiving plays `fax-receive.wav` where the old handshake played; the feed starts when it ends. Sending dials the recipient's number on the phone as it is displayed (`FaxDial` in `ios/ShareUI/FaxDial.swift` and `android/.../FaxDial.kt`, ports of `dialTones` in `tools/fax-line/fax.js`), waits 170 ms, then plays `fax-send.wav`, the send sound without its dial. `node tools/fax-line/bake.mjs` writes both WAVs into `ios/Facsimile/Sounds/` and prints the values the `FaxDial` tests check. A handle or an email address plays the handshake alone. A failed send stops the sound.

The INCOMING FAX notification plays `fax_notify.wav`, the receive sound at a quarter of its level: a notification plays at the system's notification volume, so the quarter is baked into the file. iOS takes it from the APNs `sound` key, which the server sets; Android takes it from the `fax-line` notification channel, which replaces the old `faxes` channel because a channel's sound can't change after it is made.
