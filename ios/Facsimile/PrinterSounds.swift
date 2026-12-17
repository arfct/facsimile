import AVFoundation
import OSLog
import UIKit

/// The receive sound (fax-receive.wav, from tools/fax-line/bake.mjs), then
/// the motor loop and the cut (from `tools/sounds.py`). The receive sound
/// plays at `FaxLineSound.volume`, a quarter of the current volume.
/// The session is `.ambient`: it follows the silent switch and mixes with
/// whatever else is playing.
@MainActor
final class PrinterSounds {
    static let shared = PrinterSounds()

    private var players: [String: AVAudioPlayer] = [:]
    private var prepared = false
    private let impact = UIImpactFeedbackGenerator(style: .light)
    private let cutImpact = UIImpactFeedbackGenerator(style: .rigid)

    private func prepare() {
        guard !prepared else { return }
        prepared = true
        do {
            try AVAudioSession.sharedInstance().setCategory(.ambient, options: [.mixWithOthers])
        } catch {
            Log.debug.error("Audio session: \(error.localizedDescription, privacy: .public)")
        }
        for name in ["fax-receive", "motor", "cut"] {
            guard let url = Bundle.main.url(forResource: name, withExtension: "wav") else {
                Log.debug.error("Sound \(name, privacy: .public).wav missing")
                continue
            }
            if let player = try? AVAudioPlayer(contentsOf: url) {
                player.prepareToPlay()
                players[name] = player
            }
        }
        players["motor"]?.numberOfLoops = -1
        players["motor"]?.volume = 0.6
        players["fax-receive"]?.volume = FaxLineSound.volume
        impact.prepare()
        cutImpact.prepare()
    }

    /// The receive sound's length, so the feed starts as it lands.
    var handshakeDuration: TimeInterval {
        prepare()
        return players["fax-receive"]?.duration ?? 2.77
    }

    func handshake() {
        prepare()
        play("fax-receive")
    }

    func startMotor() {
        prepare()
        impact.impactOccurred(intensity: 0.5)
        play("motor")
    }

    func stopMotor() {
        players["motor"]?.stop()
    }

    func cut() {
        prepare()
        stopMotor()
        play("cut")
        cutImpact.impactOccurred()
    }

    private func play(_ name: String) {
        guard let player = players[name] else { return }
        player.currentTime = 0
        player.play()
    }
}
