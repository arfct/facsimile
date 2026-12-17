// Fax line sounds, synthesized from the ITU-T recommendations that define them.
//
// One module for the browser demo (tools/fax-line/index.html) and the Node renderer
// (tools/fax-line/render.mjs). No dependencies. Everything is deterministic for a given
// seed, so a render can be compared sample for sample.
//
// Sources for every number are in docs/research/2026-12-16-fax-sounds.md.

// ---------------------------------------------------------------------------
// Options

export const DEFAULTS = {
  scene: "send", //         "send": this machine dials out; "receive": it answers
  sampleRate: 48000,
  seed: 7,
  number: "14155550100", // dialled, and sent back as the answerer's CSI
  ownNumber: "14155550199", // sent as the caller's TSI
  region: "us", //          dial tone and ringback: "us", "uk", "eu"
  rings: 2, //              ringback (send) or ringer (receive) cycles before the answer
  answerTone: "ans-pr", //  "ced" plain 2100 Hz, "ans-pr" with 180° phase reversals every 450 ms
  modem: "v29", //          page modem: "v27ter" 4800, "v29" 9600, "v17" 14400
  pageSeconds: 8, //        length of the page data burst
  nsf: false, //            send a vendor NSF frame before CSI/DIS
  monitor: "line", //       "line": a tap on the line; "speaker": the machine's monitor speaker
  lineNoise: -66, //        dBm0 of line hiss (white, before the channel filter)
  remoteLoss: 6, //         dB of loss on the far machine's signals
  // Stylize. Defaults leave the realistic render untouched.
  pace: 1, //               scales waits: post-dial delay, ring gaps, answer delay, preambles
  data: "qam", //           "qam": real modem signal; "noise": band-limited noise in its place
  wave: "sine", //          "sine" or "square" for tones and V.21
  crushBits: 0, //          0 = off; otherwise quantize to this many bits
  holdRate: 0, //           0 = off; otherwise sample-and-hold to this rate in Hz
  gain: 6, //               master gain in dB
};

// ---------------------------------------------------------------------------
// Small DSP helpers

/** dBm0 to linear peak amplitude for a sine. A full-scale sine is +3.14 dBm0 (G.711). */
export const dbm0 = (dbm) => 10 ** ((dbm - 3.14) / 20);
const db = (d) => 10 ** (d / 20);

function rng(seed) {
  let a = seed >>> 0;
  return () => {
    a = (a + 0x6d2b79f5) | 0;
    let t = Math.imul(a ^ (a >>> 15), 1 | a);
    t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}

function ramp(buf, sr, ms = 4) {
  const n = Math.min(Math.floor((sr * ms) / 1000), buf.length >> 1);
  for (let i = 0; i < n; i++) {
    const w = 0.5 - 0.5 * Math.cos((Math.PI * i) / n);
    buf[i] *= w;
    buf[buf.length - 1 - i] *= w;
  }
  return buf;
}

const osc = (wave) =>
  wave === "square" ? (ph) => (Math.sin(ph) >= 0 ? 0.8 : -0.8) : Math.sin;

/** Sum of sines, each [freq, amplitude]. */
function tones(sr, dur, parts, wave = "sine") {
  const n = Math.round(dur * sr);
  const out = new Float32Array(n);
  const f = osc(wave);
  for (const [hz, amp] of parts) {
    const w = (2 * Math.PI * hz) / sr;
    for (let i = 0; i < n; i++) out[i] += amp * f(w * i);
  }
  return ramp(out, sr);
}

/** RBJ biquad, applied in place. */
function biquad(buf, sr, type, f0, q = Math.SQRT1_2, gainDb = 0) {
  const w = (2 * Math.PI * f0) / sr;
  const cw = Math.cos(w);
  const al = Math.sin(w) / (2 * q);
  const A = 10 ** (gainDb / 40);
  let b0, b1, b2, a0, a1, a2;
  if (type === "lp") {
    b0 = (1 - cw) / 2; b1 = 1 - cw; b2 = b0; a0 = 1 + al; a1 = -2 * cw; a2 = 1 - al;
  } else if (type === "hp") {
    b0 = (1 + cw) / 2; b1 = -(1 + cw); b2 = b0; a0 = 1 + al; a1 = -2 * cw; a2 = 1 - al;
  } else {
    b0 = 1 + al * A; b1 = -2 * cw; b2 = 1 - al * A; a0 = 1 + al / A; a1 = -2 * cw; a2 = 1 - al / A;
  }
  let x1 = 0, x2 = 0, y1 = 0, y2 = 0;
  for (let i = 0; i < buf.length; i++) {
    const x = buf[i];
    const y = (b0 * x + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2) / a0;
    x2 = x1; x1 = x; y2 = y1; y1 = y;
    buf[i] = y;
  }
  return buf;
}

/** Telephone channel: 300 to 3400 Hz, fourth order each side. */
function lineFilter(buf, sr) {
  biquad(buf, sr, "hp", 300);
  biquad(buf, sr, "hp", 300);
  biquad(buf, sr, "lp", 3400);
  biquad(buf, sr, "lp", 3400);
  return buf;
}

/** A small monitor speaker: no lows, a presence peak, soft clipping. */
function speaker(buf, sr) {
  biquad(buf, sr, "hp", 450);
  biquad(buf, sr, "hp", 450);
  biquad(buf, sr, "peak", 2600, 1.2, 6);
  biquad(buf, sr, "lp", 6000);
  for (let i = 0; i < buf.length; i++) buf[i] = Math.tanh(buf[i] * 1.6) / 1.2;
  return buf;
}

// ---------------------------------------------------------------------------
// Call progress: dial tone, DTMF, ringback, ringer, hook clicks

const REGIONS = {
  // ITU-T E.180 supplement 2; US from ANSI T1.401 / Bellcore LSSGR.
  us: { dial: [[350, -13], [440, -13]], ring: [[440, -19], [480, -19]], cadence: [2, 4] },
  uk: { dial: [[350, -13], [440, -13]], ring: [[400, -19], [450, -19]], cadence: [0.4, 0.2, 0.4, 2] },
  eu: { dial: [[425, -10]], ring: [[425, -10]], cadence: [1, 4] },
};

const DTMF_ROWS = [697, 770, 852, 941];
const DTMF_COLS = [1209, 1336, 1477, 1633];
const DTMF_KEYS = ["123A", "456B", "789C", "*0#D"];

function dtmf(sr, key, dur, wave) {
  for (let r = 0; r < 4; r++) {
    const c = DTMF_KEYS[r].indexOf(key);
    // Low group -9 dBm0, high group -7 dBm0: 2 dB of twist, as phones send it.
    if (c >= 0) return tones(sr, dur, [[DTMF_ROWS[r], dbm0(-9)], [DTMF_COLS[c], dbm0(-7)]], wave);
  }
  return new Float32Array(Math.round(dur * sr));
}

function click(sr, rand, amp = 0.35) {
  const n = Math.round(0.03 * sr);
  const out = new Float32Array(n);
  for (let i = 0; i < n; i++) {
    const t = i / sr;
    out[i] = amp * Math.exp(-t / 0.0025) + 0.12 * amp * (rand() * 2 - 1) * Math.exp(-t / 0.006);
  }
  return out;
}

/** An electronic ringer chip: two tones swapped at 20 Hz. Representative, not a recording. */
function ringer(sr, dur, wave) {
  const n = Math.round(dur * sr);
  const out = new Float32Array(n);
  const f = osc(wave === "sine" ? "square" : wave);
  let ph = 0;
  for (let i = 0; i < n; i++) {
    const hz = Math.floor((i / sr) * 20) % 2 ? 1300 : 1000;
    ph += (2 * Math.PI * hz) / sr;
    out[i] = 0.18 * f(ph);
  }
  return ramp(out, sr, 8);
}

// ---------------------------------------------------------------------------
// T.30 tones: CNG and CED

const FAX_LEVEL = dbm0(-10);

/** CNG: 1100 Hz, 0.5 s on (T.30 §5.2.1). */
const cng = (sr, wave) => tones(sr, 0.5, [[1100, FAX_LEVEL]], wave);

/** CED: 2100 Hz for 2.6 to 4 s (T.30 §5.2.2); V.25 ANS reverses phase every 450 ms. */
function ced(sr, dur, reversals, wave) {
  const n = Math.round(dur * sr);
  const out = new Float32Array(n);
  const f = osc(wave);
  const w = (2 * Math.PI * 2100) / sr;
  for (let i = 0; i < n; i++) {
    const flip = reversals ? Math.floor(i / sr / 0.45) % 2 : 0;
    out[i] = FAX_LEVEL * f(w * i + flip * Math.PI);
  }
  return ramp(out, sr);
}

// ---------------------------------------------------------------------------
// V.21 channel 2 and HDLC: the T.30 control frames

const T30 = {
  // Frame control fields as T.30 writes them (first bit transmitted is the LSB).
  // The caller sets the X bit (bit 0) once it has received DIS.
  NSF: 0x20, CSI: 0x40, DIS: 0x80, // answerer
  TSI: 0x43, DCS: 0x83, // caller
  CFR: 0x84, MCF: 0x8c, // answerer
  EOP: 0x2f, DCN: 0xfb, // caller
};

/** FCS: CRC-16 CCITT as HDLC sends it (reflected 0x1021, init 0xFFFF, complemented). */
export function fcs(bytes) {
  let crc = 0xffff;
  for (const b of bytes) {
    crc ^= b;
    for (let i = 0; i < 8; i++) crc = crc & 1 ? (crc >>> 1) ^ 0x8408 : crc >>> 1;
  }
  crc = ~crc & 0xffff;
  return [crc & 0xff, crc >>> 8];
}

/** T.30 identity: 20 printable characters, sent last character first. */
function ident(number) {
  const s = number.replace(/[^0-9+ ]/g, "").slice(0, 20).padStart(20, " ");
  return [...s].reverse().map((c) => c.charCodeAt(0));
}

/** HDLC bitstream: 1 s of flags, then frames separated by flags, with zero-bit insertion. */
export function hdlcBits(frames, preambleSeconds = 1) {
  const FLAG = [0, 1, 1, 1, 1, 1, 1, 0];
  const bits = [];
  const flags = Math.max(1, Math.round((preambleSeconds * 300) / 8));
  for (let i = 0; i < flags; i++) bits.push(...FLAG);
  frames.forEach((f, idx) => {
    const last = idx === frames.length - 1;
    const body = [0xff, last ? 0x13 : 0x03, f.fcf, ...(f.fif || [])];
    let ones = 0;
    for (const byte of [...body, ...fcs(body)]) {
      for (let i = 0; i < 8; i++) {
        const b = (byte >> i) & 1;
        bits.push(b);
        ones = b ? ones + 1 : 0;
        if (ones === 5) {
          bits.push(0);
          ones = 0;
        }
      }
    }
    bits.push(...FLAG);
  });
  bits.push(...FLAG);
  return bits;
}

/** V.21 channel 2 FSK at 300 bit/s: mark (1) 1650 Hz, space (0) 1850 Hz, continuous phase. */
function v21(sr, bits, wave) {
  const n = Math.round((bits.length / 300) * sr);
  const out = new Float32Array(n);
  const f = osc(wave);
  let ph = 0;
  for (let i = 0; i < n; i++) {
    const bit = bits[Math.min(bits.length - 1, Math.floor((i * 300) / sr))];
    ph += (2 * Math.PI * (bit ? 1650 : 1850)) / sr;
    out[i] = FAX_LEVEL * f(ph);
  }
  return ramp(out, sr, 2);
}

// DIS and DCS information fields. Representative capability bits (V.27ter, V.29, V.17,
// fine resolution, A4, MH and MR); the FCS over them is exact.
const DIS_FIF = [0x00, 0xce, 0xf4, 0x80, 0x80, 0x81, 0x80, 0x80, 0x80, 0x18];
const DCS_FIF = { v27ter: [0x00, 0x46, 0x14, 0x00], v29: [0x00, 0x46, 0x04, 0x00], v17: [0x00, 0x46, 0x24, 0x00] };
const NSF_FIF = [0x00, 0x00, 0x0e, 0x00, 0x26, 0x5a, 0x40, 0x00, 0x00, 0x12, 0x34];

// ---------------------------------------------------------------------------
// High-speed modems: V.27ter, V.29, V.17

/** Self-synchronizing scrambler, 1 + x^-a + x^-b. */
function scrambler(a, b) {
  let reg = 0;
  return (bit) => {
    const out = bit ^ ((reg >>> (a - 1)) & 1) ^ ((reg >>> (b - 1)) & 1);
    reg = ((reg << 1) | out) & 0xffffff;
    return out;
  };
}

// Differential phase for V.27ter tribits and V.29 Q2Q3Q4, in 45° steps.
const DPHASE = { 0b001: 0, 0b000: 1, 0b010: 2, 0b011: 3, 0b111: 4, 0b110: 5, 0b100: 6, 0b101: 7 };

function rrc(t, T, beta) {
  const x = t / T;
  if (Math.abs(x) < 1e-9) return 1 - beta + (4 * beta) / Math.PI;
  if (Math.abs(Math.abs(x) - 1 / (4 * beta)) < 1e-9) {
    return (
      (beta / Math.SQRT2) *
      ((1 + 2 / Math.PI) * Math.sin(Math.PI / (4 * beta)) + (1 - 2 / Math.PI) * Math.cos(Math.PI / (4 * beta)))
    );
  }
  return (
    (Math.sin(Math.PI * x * (1 - beta)) + 4 * beta * x * Math.cos(Math.PI * x * (1 + beta))) /
    (Math.PI * x * (1 - (4 * beta * x) ** 2))
  );
}

/** Pulse-shape complex symbols onto a carrier and set the RMS to the fax level. */
function qam(sr, symbols, baud, carrier, beta) {
  const T = 1 / baud;
  const n = Math.round(symbols.length * T * sr);
  const out = new Float32Array(n);
  const span = 6;
  for (let i = 0; i < n; i++) {
    const t = i / sr;
    const k0 = Math.floor(t / T);
    let re = 0, im = 0;
    for (let k = k0 - span; k <= k0 + span; k++) {
      if (k < 0 || k >= symbols.length) continue;
      const g = rrc(t - k * T, T, beta);
      re += symbols[k][0] * g;
      im += symbols[k][1] * g;
    }
    const ph = 2 * Math.PI * carrier * t;
    out[i] = re * Math.cos(ph) - im * Math.sin(ph);
  }
  let p = 0;
  for (let i = 0; i < n; i++) p += out[i] * out[i];
  const rms = Math.sqrt(p / Math.max(1, n));
  const k = rms > 0 ? FAX_LEVEL / Math.SQRT2 / rms : 0;
  for (let i = 0; i < n; i++) out[i] *= k;
  return ramp(out, sr, 2);
}

const MODEMS = {
  v27ter: { name: "V.27ter 4800", carrier: 1800, baud: 1600, beta: 0.5 },
  v29: { name: "V.29 9600", carrier: 1700, baud: 2400, beta: 0.3 },
  v17: { name: "V.17 14400", carrier: 1800, baud: 2400, beta: 0.25 },
};

/**
 * Symbols for one high-speed burst: the modem's training, then `seconds` of data.
 * `bit()` supplies data bits (zeros for TCF, random for the page). `long` selects
 * the long training that T.30 uses before TCF.
 */
function modemSymbols(modem, seconds, bit, long, rand) {
  const s = [];
  const m = MODEMS[modem];
  const nData = Math.round(seconds * m.baud);
  if (modem === "v29") {
    // V.29 §2.5: 48 silent, 128 A/B alternations, 384 C/D equalizer conditioning, 48 scrambled ones.
    const A = [-3, 0], B = [3, -3], C = [3, 0], D = [-3, 3];
    for (let i = 0; i < 48; i++) s.push([0, 0]);
    for (let i = 0; i < 128; i++) s.push(i % 2 ? B : A);
    let prbs = 0b0101010;
    for (let i = 0; i < 384; i++) {
      const b = ((prbs >> 5) ^ (prbs >> 6)) & 1;
      prbs = ((prbs << 1) | b) & 0x7f;
      s.push(b ? D : C);
    }
    const scr = scrambler(18, 23);
    let phase = 0;
    const sym = (q1, q234) => {
      phase = (phase + DPHASE[q234]) % 8;
      const amp = phase % 2 ? (q1 ? 3 * Math.SQRT2 : Math.SQRT2) : q1 ? 5 : 3;
      const a = (phase * Math.PI) / 4;
      return [amp * Math.cos(a), amp * Math.sin(a)];
    };
    for (let i = 0; i < 48 + nData; i++) {
      const src = i < 48 ? () => 1 : bit;
      const q = [scr(src()), scr(src()), scr(src()), scr(src())];
      s.push(sym(q[0], (q[1] << 2) | (q[2] << 1) | q[3]));
    }
  } else if (modem === "v27ter") {
    // V.27ter §2.5: 180° reversals, equalizer conditioning (1074 long / 58 short), 8 scrambled ones.
    for (let i = 0; i < 50; i++) s.push(i % 2 ? [-1, 0] : [1, 0]);
    let prbs = 0b0101010;
    for (let i = 0; i < (long ? 1074 : 58); i++) {
      const b = ((prbs >> 5) ^ (prbs >> 6)) & 1;
      prbs = ((prbs << 1) | b) & 0x7f;
      s.push(b ? [-1, 0] : [1, 0]);
    }
    const scr = scrambler(6, 7);
    let phase = 0;
    for (let i = 0; i < 8 + nData; i++) {
      const src = i < 8 ? () => 1 : bit;
      const t = (scr(src()) << 2) | (scr(src()) << 1) | scr(src());
      phase = (phase + DPHASE[t]) % 8;
      const a = (phase * Math.PI) / 4;
      s.push([Math.cos(a), Math.sin(a)]);
    }
  } else {
    // V.17 §2.5: 256 A/B alternations, equalizer conditioning (2976 long / 38 short),
    // 64 bridge symbols, 48 scrambled ones. Data uses the 128-point cross without the
    // trellis encoder, which changes no audible property of the burst.
    const A = [-6, -2], B = [2, -6], C = [6, 2], D = [-2, 6];
    for (let i = 0; i < 256; i++) s.push(i % 2 ? B : A);
    const scr = scrambler(18, 23);
    const four = [A, B, C, D];
    for (let i = 0; i < (long ? 2976 : 38) + 64; i++) s.push(four[(scr(1) << 1) | scr(1)]);
    const cross = [];
    for (let y = -11; y <= 11; y += 2) {
      for (let x = -11; x <= 11; x += 2) if (!(Math.abs(x) > 7 && Math.abs(y) > 7)) cross.push([x, y]);
    }
    for (let i = 0; i < 48 + nData; i++) {
      const src = i < 48 ? () => 1 : bit;
      let idx = 0;
      for (let k = 0; k < 7; k++) idx = (idx << 1) | scr(src());
      s.push(cross[idx % cross.length]);
    }
  }
  return s;
}

function modemBurst(sr, opts, seconds, bit, long, rand) {
  const m = MODEMS[opts.modem];
  const symbols = modemSymbols(opts.modem, seconds, bit, long, rand);
  if (opts.data === "noise") return bandNoise(sr, symbols.length / m.baud, m.carrier, m.baud, rand);
  return qam(sr, symbols, m.baud, m.carrier, m.beta);
}

/** Stylized stand-in for a modem burst: noise in the modem's band at the same level. */
function bandNoise(sr, dur, carrier, baud, rand) {
  const n = Math.round(dur * sr);
  const out = new Float32Array(n);
  for (let i = 0; i < n; i++) out[i] = rand() * 2 - 1;
  biquad(out, sr, "hp", carrier - baud / 2);
  biquad(out, sr, "hp", carrier - baud / 2);
  biquad(out, sr, "lp", carrier + baud / 2);
  biquad(out, sr, "lp", carrier + baud / 2);
  let p = 0;
  for (let i = 0; i < n; i++) p += out[i] * out[i];
  const k = FAX_LEVEL / Math.SQRT2 / Math.sqrt(p / Math.max(1, n));
  for (let i = 0; i < n; i++) out[i] *= k;
  return ramp(out, sr, 2);
}

// ---------------------------------------------------------------------------
// Scenes

class Mix {
  constructor(sr) {
    this.sr = sr;
    this.parts = []; // [t0, side, samples]
    this.segments = []; // {t0, t1, label, side, kind}
  }
  put(t0, side, samples, label, kind) {
    this.parts.push([t0, side, samples]);
    const t1 = t0 + samples.length / this.sr;
    if (label) this.segments.push({ t0, t1, label, side, kind });
    return t1;
  }
  mark(t0, t1, label, side, kind) {
    this.segments.push({ t0, t1, label, side, kind });
  }
  render(end) {
    const n = Math.ceil(end * this.sr);
    const out = { local: new Float32Array(n), remote: new Float32Array(n) };
    for (const [t0, side, s] of this.parts) {
      const o = out[side];
      const i0 = Math.round(t0 * this.sr);
      for (let i = 0; i < s.length && i0 + i < n; i++) o[i0 + i] += s[i];
    }
    return out;
  }
}

/** The T.30 exchange from the answer onwards. `me` is the side this machine is on. */
function handshake(mix, t, o, rand, caller, answerer) {
  const { sr, wave } = { sr: mix.sr, wave: o.wave };
  const gap = 0.075; // T.30 §5.3.2.2: 75 ± 20 ms between messages
  const pre = o.pace;
  const bits = () => (rand() < 0.5 ? 1 : 0);
  const frames = (label, list, side) => {
    const b = hdlcBits(list, pre);
    t = mix.put(t, side, v21(sr, b, wave), label, "v21") + gap;
  };

  // Answerer: CED, then its identity and capabilities.
  t = mix.put(t, answerer, ced(sr, 3.0, o.answerTone === "ans-pr", wave), "CED 2100 Hz", "tone") + gap;
  const dis = [{ fcf: T30.CSI, fif: ident(o.number) }, { fcf: T30.DIS, fif: DIS_FIF }];
  if (o.nsf) dis.unshift({ fcf: T30.NSF, fif: NSF_FIF });
  frames(o.nsf ? "NSF CSI DIS" : "CSI DIS", dis, answerer);

  // Caller: its identity and the chosen mode, then 1.5 s of zeros to train on (TCF).
  frames("TSI DCS", [{ fcf: T30.TSI, fif: ident(o.ownNumber) }, { fcf: T30.DCS, fif: DCS_FIF[o.modem] }], caller);
  t = mix.put(t, caller, modemBurst(sr, o, 1.5, () => 0, true, rand), `TCF ${MODEMS[o.modem].name}`, "modem");
  t += 0.075;

  // Answerer: confirmation to receive.
  frames("CFR", [{ fcf: T30.CFR }], answerer);

  // Caller: the page.
  t = mix.put(t, caller, modemBurst(sr, o, o.pageSeconds, bits, false, rand), "Page data", "modem") + gap;

  // Post-message: end of procedure, confirmation, disconnect.
  frames("EOP", [{ fcf: T30.EOP }], caller);
  frames("MCF", [{ fcf: T30.MCF }], answerer);
  frames("DCN", [{ fcf: T30.DCN }], caller);
  return t;
}

function sendScene(mix, o, rand) {
  const { sr } = mix;
  const reg = REGIONS[o.region] || REGIONS.us;
  let t = 0.2;
  // Off hook, dial tone.
  t = mix.put(t, "local", click(sr, rand), "Off hook", "click");
  const dt = 1.2 * o.pace;
  mix.put(t, "remote", tones(sr, dt, reg.dial.map(([f, l]) => [f, dbm0(l)]), o.wave), "Dial tone", "tone");
  t += dt;
  // DTMF at 100 ms on, 100 ms off: a typical autodialler (minimum is 40/40 ms).
  const t0 = t;
  for (const k of o.number) {
    mix.put(t, "local", dtmf(sr, k, 0.1, o.wave));
    t += 0.2;
  }
  mix.mark(t0, t, `DTMF ${o.number}`, "local", "dtmf");
  // Post-dial delay, then ringback; CNG every 3.5 s from the end of dialling.
  const pdd = 2.0 * o.pace;
  const ringStart = t + pdd;
  let rt = ringStart;
  let lastOn = rt;
  for (let r = 0; r < o.rings; r++) {
    const cycleStart = rt;
    reg.cadence.forEach((d, i) => {
      if (i % 2 === 0) lastOn = mix.put(rt, "remote", tones(sr, d, reg.ring.map(([f, l]) => [f, dbm0(l)]), o.wave));
      rt += i % 2 ? d * o.pace : d;
    });
    mix.mark(cycleStart, lastOn, "Ringback", "remote", "tone");
  }
  // Answer one second into the silence after the last ring.
  const answer = lastOn + 1.0 * o.pace;
  mix.put(answer, "remote", click(sr, rand, 0.25), "Answer", "click");
  // CED follows 1.8 to 2.5 s after the answer on most networks; T.30 asks for at least 0.2 s.
  const cedAt = answer + 2.0 * o.pace;
  for (let c = t + 0.1; c + 0.5 < cedAt; c += 3.5) mix.put(c, "local", cng(sr, o.wave), "CNG 1100 Hz", "tone");
  t = handshake(mix, cedAt, o, rand, "local", "remote");
  t = mix.put(t + 0.2, "local", click(sr, rand), "On hook", "click");
  return t + 0.5;
}

function receiveScene(mix, o, rand) {
  const { sr } = mix;
  const reg = REGIONS[o.region] || REGIONS.us;
  let t = 0.2;
  // The machine's own ringer; nothing is on the line until it answers.
  let lastOn = t;
  for (let r = 0; r < o.rings; r++) {
    const cycleStart = t;
    reg.cadence.forEach((d, i) => {
      if (i % 2 === 0) lastOn = mix.put(t, "local", ringer(sr, d, o.wave));
      t += i % 2 ? d * o.pace : d;
    });
    mix.mark(cycleStart, lastOn, "Ringer", "local", "ring");
  }
  const answer = lastOn + 1.0 * o.pace;
  mix.put(answer, "local", click(sr, rand), "Off hook", "click");
  // The caller has been sending CNG since it dialled; the phase of the cycle is arbitrary.
  const cedAt = answer + 2.0 * o.pace;
  for (let c = answer + 0.4; c + 0.5 < cedAt; c += 3.5) mix.put(c, "remote", cng(sr, o.wave), "CNG 1100 Hz", "tone");
  t = handshake(mix, cedAt, o, rand, "remote", "local");
  t = mix.put(t + 0.2, "local", click(sr, rand), "On hook", "click");
  return t + 0.5;
}

/**
 * Render a scene. Returns { samples, sampleRate, duration, segments }.
 * `segments` labels each part of the call with its time span and side.
 */
export function render(options = {}) {
  const o = { ...DEFAULTS, ...options };
  const sr = o.sampleRate;
  const rand = rng(o.seed);
  const mix = new Mix(sr);
  const end = (o.scene === "receive" ? receiveScene : sendScene)(mix, o, rand);
  const { local, remote } = mix.render(end);

  // Both sides meet on the line: the far side attenuated, hiss under everything,
  // all of it band-limited by the channel.
  const noise = dbm0(o.lineNoise);
  const loss = db(-o.remoteLoss);
  const out = new Float32Array(local.length);
  for (let i = 0; i < out.length; i++) out[i] = local[i] + remote[i] * loss + noise * (rand() * 2 - 1);
  lineFilter(out, sr);
  if (o.monitor === "speaker") speaker(out, sr);

  // Stylize.
  if (o.holdRate > 0) {
    const step = sr / o.holdRate;
    let held = 0;
    for (let i = 0; i < out.length; i++) {
      if (i % step < 1) held = out[i];
      out[i] = held;
    }
  }
  const g = db(o.gain);
  const q = o.crushBits > 0 ? 2 ** (o.crushBits - 1) : 0;
  for (let i = 0; i < out.length; i++) {
    let v = out[i] * g;
    if (q) v = Math.round(v * q) / q;
    out[i] = Math.max(-1, Math.min(1, v));
  }
  mix.segments.sort((a, b) => a.t0 - b.t0);
  return { samples: out, sampleRate: sr, duration: out.length / sr, segments: mix.segments };
}

// ---------------------------------------------------------------------------
// Iconic: a short, soft stylization built from the same parts
//
// Fast, blended DTMF dialling (send only), a CNG blip, a 2100 Hz answer tone with one phase reversal, one V.21 burst of
// real flags and a CSI frame, then the page signal flies past the listener
// like a jet: Doppler pitch drop as it passes, then it recedes, quieter, duller
// and off to one side, until it pops in the distance.
//
// Receiving opens with the same handshake, then lands: the page signal comes
// in from the distance on that side, Doppler-high, slowing until it settles
// in front of the listener at its true pitch, and touches down.

export const ICONIC = {
  scene: "send", //  "send": take-off and fly away; "receive": approach and land
  sampleRate: 48000,
  seed: 7,
  number: "1-415-555-0100", // dialled as written; digits only in the CSI frame
  modem: "v29",
  speed: 1, //       scales every duration of the handshake
  dial: 0.06, //     send: seconds per DTMF digit, tone plus gap, 0 = no dialling
  dialGap: 0.018, // seconds of silence at the end of each digit
  dialGlide: 12, //  ms of glide from one digit's pair of tones to the next
  dialPause: 0.22, // seconds of silence between the dialling and the handshake
  cng: 0.16, //      seconds of 1100 Hz
  ced: 0.42, //      seconds of 2100 Hz, phase reversal at the midpoint
  v21: 0.36, //      seconds of V.21
  fly: 1.2, //       seconds from the start of the page signal to the pop
  pass: 0.1, //      send: seconds into the flyby when the signal is closest
  mach: 0.22, //     source speed over the speed of sound: sets the Doppler drop
  near: 0.05, //     closest distance, in seconds of travel at that speed
  air: 0.35, //      level of the wind noise riding with the signal
  pan: 0.8, //       how far to the side it ends up, 0 = centre, 1 = hard right
  soften: 3200, //   low-pass corner in Hz for the handshake
  glide: 2.5, //     ms of glide between V.21 mark and space
  room: 0.14, //     wet level of a small room, 0 = dry
  pop: 0.35, //      level of the pop (send) or touchdown (receive), 0 = none
  gain: 0, //        dB
};

/** Sine tone with soft attack and release. */
function softTone(sr, dur, hz, amp, reverseAt = -1) {
  const n = Math.round(dur * sr);
  const out = new Float32Array(n);
  const w = (2 * Math.PI * hz) / sr;
  const flip = reverseAt < 0 ? Infinity : Math.round(reverseAt * sr);
  for (let i = 0; i < n; i++) out[i] = amp * Math.sin(w * i + (i >= flip ? Math.PI : 0));
  // A V.25 reversal is a hard 180° jump; smooth it over 6 ms so it reads as a soft dip.
  if (flip < n) {
    const h = Math.round(0.006 * sr);
    for (let i = Math.max(0, flip - h); i < Math.min(n, flip + h); i++) out[i] *= Math.abs(i - flip) / h;
  }
  return ramp(out, sr, 18);
}

/** V.21 channel 2 with a glide between the two frequencies. */
function softV21(sr, bits, dur, amp, glideMs) {
  const n = Math.round(dur * sr);
  const out = new Float32Array(n);
  const a = glideMs > 0 ? 1 - Math.exp(-1 / ((glideMs / 1000) * sr)) : 1;
  let hz = 1650, ph = 0;
  for (let i = 0; i < n; i++) {
    const bit = bits[Math.floor((i * 300) / sr) % bits.length];
    hz += a * ((bit ? 1650 : 1850) - hz);
    ph += (2 * Math.PI * hz) / sr;
    out[i] = amp * Math.sin(ph);
  }
  return ramp(out, sr, 12);
}

/**
 * A source moving along a line past the listener. `path(t)` gives its position x and
 * velocity vx, in units where the speed of sound is 1; it passes at distance d0.
 * For each output sample: playback position (Doppler: rate = 1 / (1 + radial speed)),
 * gain (d0 / distance), low-pass corner (air absorption, falls with distance) and pan
 * (which side of the listener it is on).
 */
function moving(src, sr, dur, path, d0, o, rand, fadeIn, fadeOut) {
  const n = Math.round(dur * sr);
  const L = new Float32Array(n), R = new Float32Array(n);
  let pos = 0, lp1 = 0, lp2 = 0, nlp = 0;
  for (let i = 0; i < n; i++) {
    const t = i / sr;
    const { x, vx } = path(t);
    const r = Math.hypot(x, d0);
    pos += 1 / (1 + (x * vx) / r);
    const j = Math.min(src.length - 2, Math.floor(pos));
    const f = pos - Math.floor(pos);
    // Wind: low-passed noise that rides with the signal.
    nlp += 0.08 * (rand() * 2 - 1 - nlp);
    const y = src[j] * (1 - f) + src[j + 1] * f + o.air * 4 * FAX_LEVEL * nlp;
    const near = d0 / r;
    const fc = Math.max(250, 6000 * near ** 0.7);
    const k = 1 - Math.exp((-2 * Math.PI * fc) / sr);
    lp1 += k * (y - lp1);
    lp2 += k * (lp1 - lp2);
    const env = Math.min(1, t / fadeIn) ** 1.5 * Math.min(1, (dur - t) / fadeOut) ** 1.5;
    const g = near ** 0.85 * env;
    const p = Math.max(-1, Math.min(1, (x / r) * o.pan));
    const th = ((p + 1) * Math.PI) / 4;
    L[i] = lp2 * g * Math.cos(th) * Math.SQRT2;
    R[i] = lp2 * g * Math.sin(th) * Math.SQRT2;
  }
  return [L, R];
}

/** Send: constant speed, closest at `pass`, then away to the right. */
function takeOff(src, sr, o, rand) {
  const v = o.mach;
  const path = (t) => ({ x: v * (t - o.pass), vx: v });
  return moving(src, sr, o.fly, path, Math.max(1e-3, o.near * v), o, rand, 0.03, o.fly * 0.25);
}

/** Receive: in from the right at `mach`, decelerating evenly to a stop beside the listener. */
function landing(src, sr, o, rand) {
  const v = o.mach, T = o.fly;
  const path = (t) => {
    const u = Math.max(0, 1 - t / T);
    return { x: ((v * T) / 2) * u * u, vx: -v * u };
  };
  return moving(src, sr, T, path, Math.max(1e-3, o.near * v), o, rand, T * 0.3, 0.015);
}

/** Touchdown: a low thump with a short bubble that rises, the pop's mirror. */
function softTouch(sr, amp) {
  const n = Math.round(0.14 * sr);
  const out = new Float32Array(n);
  let ph = 0, ph2 = 0;
  for (let i = 0; i < n; i++) {
    const t = i / sr;
    const hz = 700 - 480 * Math.exp(-t / 0.014);
    const lo = 70 + 50 * Math.exp(-t / 0.02);
    ph += (2 * Math.PI * hz) / sr;
    ph2 += (2 * Math.PI * lo) / sr;
    const atk = Math.min(1, t / 0.003);
    out[i] = amp * atk * (0.5 * Math.sin(ph) * Math.exp(-t / 0.022) + Math.sin(ph2) * Math.exp(-t / 0.05));
  }
  return out;
}

/**
 * DTMF dialling as one continuous gesture: a low and a high oscillator that glide
 * from one digit's row and column frequencies to the next, with a soft dip between
 * digits, or `gap` seconds of silence at the end of each digit. Any run of other characters (dash, space, brackets, dot)
 * is one silent half-digit pause; the tones fade out and back in around it.
 */
function softDial(sr, number, per, glideMs, amp, gap = 0) {
  const steps = [];
  for (const c of number) {
    const r = DTMF_KEYS.findIndex((row) => row.includes(c));
    if (r >= 0) steps.push({ dur: per, pair: [DTMF_ROWS[r], DTMF_COLS[DTMF_KEYS[r].indexOf(c)]] });
    else if (steps.length && steps[steps.length - 1].pair) steps.push({ dur: per / 2, pair: null });
  }
  while (steps.length && !steps[steps.length - 1].pair) steps.pop();
  const total = steps.reduce((x, st) => x + st.dur, 0);
  const n = Math.round(total * sr);
  const out = new Float32Array(n);
  if (!n) return out;
  const a = glideMs > 0 ? 1 - Math.exp(-1 / ((glideMs / 1000) * sr)) : 1;
  const e = 1 - Math.exp(-1 / (0.003 * sr)); // 3 ms fade around gaps and pauses
  let lo = steps[0].pair[0], hi = steps[0].pair[1], pl = 0, ph = 0, env = 0;
  let s0 = 0, k = 0;
  for (let i = 0; i < n; i++) {
    const t = i / sr;
    while (k < steps.length - 1 && t >= s0 + steps[k].dur) s0 += steps[k++].dur;
    const st = steps[k];
    const u = (t - s0) / st.dur;
    if (st.pair) {
      lo += a * (st.pair[0] - lo);
      hi += a * (st.pair[1] - hi);
    }
    const on = st.pair && (k === steps.length - 1 || t - s0 < st.dur - gap);
    env += e * ((on ? 1 : 0) - env);
    pl += (2 * Math.PI * lo) / sr;
    ph += (2 * Math.PI * hi) / sr;
    const dip = st.pair && gap <= 0 ? 0.55 + 0.45 * Math.sin(Math.PI * u) : 1;
    out[i] = amp * env * dip * (0.45 * Math.sin(pl) + 0.55 * Math.sin(ph));
  }
  return ramp(out, sr, 15);
}

/** A soft pop: a sine bubble whose pitch drops fast, plus a short low thump. */
function softPop(sr, amp) {
  const n = Math.round(0.12 * sr);
  const out = new Float32Array(n);
  let ph = 0, ph2 = 0;
  for (let i = 0; i < n; i++) {
    const t = i / sr;
    const hz = 260 + 1500 * Math.exp(-t / 0.012);
    ph += (2 * Math.PI * hz) / sr;
    ph2 += (2 * Math.PI * 95) / sr;
    const atk = Math.min(1, t / 0.0015);
    out[i] = amp * atk * (Math.sin(ph) * Math.exp(-t / 0.028) + 0.6 * Math.sin(ph2) * Math.exp(-t / 0.04));
  }
  return out;
}

/** A small room: four damped combs in parallel, one allpass after. */
function room(buf, sr, wet) {
  if (wet <= 0) return buf;
  const out = new Float32Array(buf.length);
  for (const ms of [23.3, 29.7, 31.9, 37.1]) {
    const d = Math.round((ms / 1000) * sr);
    const line = new Float32Array(d);
    let k = 0, lp = 0;
    for (let i = 0; i < buf.length; i++) {
      const y = line[k];
      lp = lp + 0.35 * (y - lp);
      line[k] = buf[i] + 0.72 * lp;
      out[i] += y / 4;
      k = (k + 1) % d;
    }
  }
  const d = Math.round(0.0051 * sr), line = new Float32Array(d);
  for (let i = 0, k = 0; i < out.length; i++, k = (k + 1) % d) {
    const x = out[i], y = line[k] - 0.5 * x;
    line[k] = x + 0.5 * y;
    out[i] = y;
  }
  for (let i = 0; i < buf.length; i++) buf[i] += wet * out[i];
  return buf;
}

/** Render the iconic version. Same return shape as render(). */
/**
 * The dialled number alone, mono, as the apps make it on the phone
 * (ios/ShareUI/FaxDial.swift, android/.../FaxDial.kt): same digits, timing and level.
 */
export function dialTones(number, options = {}) {
  const o = { ...ICONIC, ...options };
  const k = o.speed;
  return softDial(o.sampleRate, number, o.dial * k, o.dialGlide, 0.32 * 0.9, o.dialGap * k);
}

export function renderIconic(options = {}) {
  const o = { ...ICONIC, ...options };
  const sr = o.sampleRate;
  const rand = rng(o.seed);
  const k = o.speed;
  const receive = o.scene === "receive";
  const mix = new Mix(sr);
  const amp = 0.32;
  const m = MODEMS[o.modem];
  const level = amp / FAX_LEVEL;
  const center = []; // [t0, samples]: softened, centred
  const moved = []; // [t0, [L, R]]
  const side = ((o.pan + 1) * Math.PI) / 4;
  let t = 0.05;

  const cngTone = () => softTone(sr, o.cng * k, 1100, amp * 0.8);
  const cedTone = () => softTone(sr, o.ced * k, 2100, amp * 0.85, (o.ced * k) / 2);
  const burst = (fcf, fif) => softV21(sr, hdlcBits([{ fcf, fif }], 0.08), o.v21 * k, amp, o.glide);
  const put = (buf, label, sideName, kind) => {
    center.push([t, buf]);
    mix.mark(t, t + buf.length / sr, label, sideName, kind);
    return t + buf.length / sr;
  };
  // Enough page signal for the Doppler read-ahead, from past the training.
  const syms = modemSymbols(o.modem, o.fly * 1.6 + 0.5, () => (rand() < 0.5 ? 1 : 0), false, rand);
  const src = qam(sr, syms, m.baud, m.carrier, m.beta);
  const page = src.subarray(Math.round(0.25 * sr));

  // Sending dials first. The dial stays dry (no filters, no room): the apps
  // make it on the phone and play it ahead of the baked rest (bakeSend).
  let dialBuf = null;
  if (!receive && o.dial > 0) {
    dialBuf = dialTones(o.number, o);
    mix.mark(t, t + dialBuf.length / sr, `DTMF ${o.number}`, "local", "dtmf");
    t += dialBuf.length / sr + o.dialPause * k;
  }
  // Both scenes share the same handshake.
  t = put(cngTone(), "CNG 1100 Hz", "local", "tone") + 0.09 * k;
  t = put(cedTone(), "CED 2100 Hz", "remote", "tone") + 0.05 * k;
  t = put(burst(T30.CSI, ident(o.number)), "V.21 CSI", "remote", "v21") + 0.04 * k;

  if (!receive) {
    const lr = takeOff(page, sr, o, rand);
    moved.push([t, lr]);
    mix.mark(t, t + o.fly, `Page ${m.name}, flying away`, "local", "modem");
    t += o.fly;
    if (o.pop > 0) {
      moved.push([t - 0.01, [softPop(sr, o.pop * amp * Math.cos(side) * Math.SQRT2), softPop(sr, o.pop * amp * Math.sin(side) * Math.SQRT2)]]);
      mix.mark(t, t + 0.12, "Pop", "local", "click");
    }
  } else {
    const lr = landing(page, sr, o, rand);
    moved.push([t, lr]);
    mix.mark(t, t + o.fly, `Page ${m.name}, landing`, "remote", "modem");
    t += o.fly;
    if (o.pop > 0) {
      center.push([t - 0.005, softTouch(sr, o.pop * amp * 1.3)]);
      mix.mark(t, t + 0.14, "Touchdown", "remote", "click");
    }
  }
  t += 0.4;

  const n = Math.ceil(t * sr);
  const mono = new Float32Array(n);
  for (const [t0, b] of center) {
    const i0 = Math.round(t0 * sr);
    for (let i = 0; i < b.length && i0 + i < n; i++) mono[i0 + i] += b[i];
  }
  biquad(mono, sr, "hp", 180);
  biquad(mono, sr, "lp", o.soften, 0.6);
  biquad(mono, sr, "lp", o.soften * 1.6, 0.6);
  const Lc = mono.slice(), Rc = mono.slice();
  for (const [t0, [l, r]] of moved) {
    const i0 = Math.round(t0 * sr);
    const isPage = l.length > 0.5 * sr;
    if (isPage) {
      biquad(l, sr, "hp", 150);
      biquad(r, sr, "hp", 150);
    }
    const g = isPage ? level * 0.7 : 1;
    for (let i = 0; i < l.length && i0 + i < n; i++) {
      Lc[i0 + i] += l[i] * g;
      Rc[i0 + i] += r[i] * g;
    }
  }
  room(Lc, sr, o.room);
  room(Rc, sr, o.room * 1.1);
  if (dialBuf) {
    const i0 = Math.round(0.05 * sr);
    for (let i = 0; i < dialBuf.length; i++) {
      Lc[i0 + i] += dialBuf[i];
      Rc[i0 + i] += dialBuf[i];
    }
  }
  const gg = db(o.gain);
  const out = new Float32Array(n);
  for (let i = 0; i < n; i++) {
    Lc[i] = Math.max(-1, Math.min(1, Lc[i] * gg));
    Rc[i] = Math.max(-1, Math.min(1, Rc[i] * gg));
    out[i] = (Lc[i] + Rc[i]) / 2;
  }
  mix.segments.sort((a, b) => a.t0 - b.t0);
  return { samples: out, channels: [Lc, Rc], sampleRate: sr, duration: n / sr, segments: mix.segments };
}

/** 16-bit PCM WAV from one channel or an array of channels. */
export function wav(samples, sampleRate) {
  const ch = Array.isArray(samples) ? samples : [samples];
  const n = ch[0].length, c = ch.length;
  const buf = new ArrayBuffer(44 + n * 2 * c);
  const v = new DataView(buf);
  const str = (o, s) => [...s].forEach((x, i) => v.setUint8(o + i, x.charCodeAt(0)));
  str(0, "RIFF");
  v.setUint32(4, 36 + n * 2 * c, true);
  str(8, "WAVE");
  str(12, "fmt ");
  v.setUint32(16, 16, true);
  v.setUint16(20, 1, true);
  v.setUint16(22, c, true);
  v.setUint32(24, sampleRate, true);
  v.setUint32(28, sampleRate * 2 * c, true);
  v.setUint16(32, 2 * c, true);
  v.setUint16(34, 16, true);
  str(36, "data");
  v.setUint32(40, n * 2 * c, true);
  for (let i = 0; i < n; i++) {
    for (let k = 0; k < c; k++) {
      const x = Math.max(-1, Math.min(1, ch[k][i]));
      v.setInt16(44 + (i * c + k) * 2, Math.round(x * 32767), true);
    }
  }
  return new Uint8Array(buf);
}

export { MODEMS, REGIONS, T30 };
