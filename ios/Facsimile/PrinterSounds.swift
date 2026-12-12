import AVFoundation
import OSLog
import UIKit

/// The handshake, the motor loop and the cut, from `tools/sounds.py`.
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
        for name in ["handshake", "motor", "cut"] {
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
        impact.prepare()
        cutImpact.prepare()
    }

    /// The handshake's length, so the feed can start when it ends.
    var handshakeDuration: TimeInterval {
        prepare()
        return players["handshake"]?.duration ?? 1.7
    }

    func handshake() {
        prepare()
        play("handshake")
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
