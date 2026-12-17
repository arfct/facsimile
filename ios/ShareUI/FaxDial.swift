import AVFoundation
import OSLog

/// The number dialled as DTMF, made on the phone: a port of `softDial` and
/// `dialTones` in tools/fax-line/fax.js, same timing and level. Each digit is
/// 60 ms, 42 ms of its two tones and an 18 ms gap, the tones gliding over
/// 12 ms into the next digit's; a run of anything else (a space, a dash) is a
/// 30 ms pause. tools/fax-line/bake.mjs prints the values the tests expect.
enum FaxDial {
    static let sampleRate = 48_000.0
    static let perDigit = 0.06
    static let gap = 0.018
    static let glideMs = 12.0
    static let level = 0.32 * 0.9

    private static let rows = [697.0, 770, 852, 941]
    private static let cols = [1209.0, 1336, 1477, 1633]
    private static let keys = ["123A", "456B", "789C", "*0#D"].map { Array($0) }

    /// Mono samples at 48 kHz; empty when `number` has no digits.
    static func tones(_ number: String) -> [Float] {
        struct Step { var dur: Double; var pair: (Double, Double)? }
        var steps: [Step] = []
        for c in number {
            if let r = keys.firstIndex(where: { $0.contains(c) }) {
                steps.append(Step(dur: perDigit, pair: (rows[r], cols[keys[r].firstIndex(of: c)!])))
            } else if let last = steps.last, last.pair != nil {
                steps.append(Step(dur: perDigit / 2, pair: nil))
            }
        }
        while let last = steps.last, last.pair == nil { steps.removeLast() }
        let total = steps.reduce(0) { $0 + $1.dur }
        let n = Int((total * sampleRate).rounded())
        guard n > 0, let first = steps.first?.pair else { return [] }
        var out = [Float](repeating: 0, count: n)
        let a = 1 - exp(-1 / ((glideMs / 1000) * sampleRate))
        let e = 1 - exp(-1 / (0.003 * sampleRate))
        var lo = first.0, hi = first.1, pl = 0.0, ph = 0.0, env = 0.0
        var s0 = 0.0, k = 0
        for i in 0..<n {
            let t = Double(i) / sampleRate
            while k < steps.count - 1, t >= s0 + steps[k].dur {
                s0 += steps[k].dur
                k += 1
            }
            let st = steps[k]
            if let pair = st.pair {
                lo += a * (pair.0 - lo)
                hi += a * (pair.1 - hi)
            }
            let on = st.pair != nil && (k == steps.count - 1 || t - s0 < st.dur - gap)
            env += e * ((on ? 1 : 0) - env)
            pl += 2 * Double.pi * lo / sampleRate
            ph += 2 * Double.pi * hi / sampleRate
            out[i] = Float(level * env * (0.45 * sin(pl) + 0.55 * sin(ph)))
        }
        // 15 ms raised-cosine fade at both ends, as `ramp` does.
        let m = min(Int(sampleRate * 15 / 1000), n >> 1)
        for i in 0..<m {
            let w = Float(0.5 - 0.5 * cos(Double.pi * Double(i) / Double(m)))
            out[i] *= w
            out[n - 1 - i] *= w
        }
        return out
    }
}

/// The send sound: the number dialled on the phone, a pause, then the baked
/// handshake, flyby and pop (fax-send.wav), joined into one WAV and played at
/// a quarter of the current volume. The receive sound is `PrinterSounds`'.
@MainActor
final class FaxLineSound {
    static let shared = FaxLineSound()

    /// Both fax line sounds play at this share of the current volume.
    static let volume: Float = 0.25
    /// Silence between the last digit and fax-send.wav, which starts with a
    /// 50 ms lead-in of its own: ICONIC.dialPause in fax.js is 220 ms.
    static let pause = 0.17

    private var player: AVAudioPlayer?

    /// Dials `number` as written, then the handshake. A number with no
    /// digits, such as a handle, plays the handshake alone.
    func send(dialling number: String) {
        do {
            try AVAudioSession.sharedInstance().setCategory(.ambient, options: [.mixWithOthers])
        } catch {
            Log.share.error("Audio session: \(error.localizedDescription, privacy: .public)")
        }
        guard let url = Bundle.main.url(forResource: "fax-send", withExtension: "wav"),
              let baked = try? Data(contentsOf: url),
              let pcm = Self.pcm(baked) else {
            Log.share.error("Sound fax-send.wav missing")
            return
        }
        let dial = FaxDial.tones(number)
        let gap = dial.isEmpty ? 0 : Int(Self.pause * FaxDial.sampleRate)
        var body = Data(capacity: (dial.count + gap) * 4 + pcm.count)
        for v in dial {
            let s = Int16((max(-1, min(1, v)) * 32767).rounded())
            withUnsafeBytes(of: s.littleEndian) { body.append(contentsOf: $0); body.append(contentsOf: $0) }
        }
        body.append(Data(count: gap * 4))
        body.append(pcm)
        do {
            let p = try AVAudioPlayer(data: Self.wav(stereo16: body))
            p.volume = Self.volume
            p.play()
            player = p
        } catch {
            Log.share.error("Send sound: \(error.localizedDescription, privacy: .public)")
        }
    }

    func stop() {
        player?.stop()
        player = nil
    }

    /// The `data` chunk of a 48 kHz 16-bit stereo WAV.
    nonisolated static func pcm(_ wav: Data) -> Data? {
        let b = [UInt8](wav)
        func le32(_ i: Int) -> Int { Int(b[i]) | Int(b[i + 1]) << 8 | Int(b[i + 2]) << 16 | Int(b[i + 3]) << 24 }
        guard b.count >= 12, b[0..<4] == [0x52, 0x49, 0x46, 0x46] else { return nil }
        var i = 12
        while i + 8 <= b.count {
            let size = le32(i + 4)
            if b[i..<i + 4] == [0x64, 0x61, 0x74, 0x61] {
                return Data(b[(i + 8)..<min(b.count, i + 8 + size)])
            }
            i += 8 + size + (size & 1)
        }
        return nil
    }

    nonisolated static func wav(stereo16 body: Data) -> Data {
        var d = Data()
        func u32(_ v: Int) { withUnsafeBytes(of: UInt32(v).littleEndian) { d.append(contentsOf: $0) } }
        func u16(_ v: Int) { withUnsafeBytes(of: UInt16(v).littleEndian) { d.append(contentsOf: $0) } }
        let rate = Int(FaxDial.sampleRate)
        d.append(contentsOf: Array("RIFF".utf8)); u32(36 + body.count)
        d.append(contentsOf: Array("WAVEfmt ".utf8)); u32(16); u16(1); u16(2); u32(rate); u32(rate * 4); u16(4); u16(16)
        d.append(contentsOf: Array("data".utf8)); u32(body.count)
        d.append(body)
        return d
    }
}
