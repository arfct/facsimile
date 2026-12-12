import Foundation
import UIKit
import WidgetKit

/// This phone as a station: registers, long-polls while the app is open,
/// renders each transmission, saves it, confirms it.
@MainActor
@Observable
final class Station {
    let store: FaxStore
    var config: StationConfig?
    /// Every fax on the roll, oldest first.
    var faxes: [SavedFax] = []
    /// The fax now feeding out of the slot, if any.
    var printing: SavedFax?
    /// Set to show the arrival of a fax already in `faxes`.
    var printQueue: [SavedFax] = []

    private var pollTask: Task<Void, Never>?

    init(store: FaxStore = .shared) {
        self.store = store
        self.config = store.loadConfig()
        self.faxes = store.listFaxes()
    }

    var needsSetup: Bool { config?.isRegistered != true }

    // MARK: Setup

    enum RegisterFailure: LocalizedError {
        case claimed(String)
        case badNumber
        case badServer
        case other(String)

        var errorDescription: String? {
            switch self {
            case .claimed(let n): "\(PhoneNumber.display(n)) IS ALREADY CLAIMED BY ANOTHER STATION."
            case .badNumber: "NOT A FAX NO. WRITE IT WITH ITS COUNTRY CODE, E.G. +1 510 555 0142."
            case .badServer: "BAD SERVER ADDRESS."
            case .other(let s): "NOT REGISTERED. \(s.uppercased())"
            }
        }
    }

    /// Claims `number` for this phone. A `409` means another station holds it.
    func register(name: String, number rawNumber: String, server: String) async throws {
        guard let number = PhoneNumber.e164(rawNumber, region: PhoneNumber.localeRegion) else {
            throw RegisterFailure.badNumber
        }
        guard let url = URL(string: server), url.scheme != nil else { throw RegisterFailure.badServer }
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        // The same station re-saving its own name keeps its claim.
        if var current = config, current.isRegistered, current.number == number, current.server == server {
            current.name = name
            try store.saveConfig(current)
            config = current
            return
        }
        do {
            let reg = try await APIClient(server: url).register(name: name, number: number)
            let next = StationConfig(server: server, name: name, number: number, stationID: reg.id, token: reg.token)
            try store.saveConfig(next)
            config = next
            Log.station.info("Registered station \(reg.id, privacy: .public) as \(number, privacy: .public)")
            startPolling()
        } catch let error as APIError where error.status == 409 {
            Log.station.error("Register 409 for \(number, privacy: .public)")
            throw RegisterFailure.claimed(number)
        } catch let error as RegisterFailure {
            throw error
        } catch {
            Log.station.error("Register failed: \(error.localizedDescription, privacy: .public)")
            throw RegisterFailure.other(error.localizedDescription)
        }
    }

    // MARK: Receiving

    func startPolling() {
        guard pollTask == nil, config?.isRegistered == true else { return }
        pollTask = Task { [weak self] in
            var backoff: Double = 1
            while !Task.isCancelled {
                guard let self else { return }
                do {
                    let got = try await self.pollOnce(wait: 25)
                    backoff = 1
                    if !got { continue }
                } catch is CancellationError {
                    return
                } catch {
                    if Task.isCancelled { return }
                    Log.station.error("Poll failed: \(error.localizedDescription, privacy: .public); retry in \(backoff) s")
                    try? await Task.sleep(for: .seconds(backoff))
                    backoff = min(backoff * 2, 30)
                }
            }
        }
        Log.station.info("Polling started")
    }

    func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
    }

    /// One poll. Returns true when a transmission came and was handled.
    @discardableResult
    func pollOnce(wait: Int) async throws -> Bool {
        guard let config, let id = config.stationID, let client = APIClient(config: config) else { return false }
        guard let data = try await client.poll(stationID: id, wait: wait) else { return false }
        await receive(data, client: client)
        return true
    }

    private func receive(_ data: Data, client: APIClient) async {
        guard let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let transmission = try? JSONDecoder().decode(Transmission.self, from: data)
        else {
            Log.station.error("Poll returned JSON that is not a transmission")
            return
        }
        let tid = transmission.id
        Log.station.info("Transmission \(tid, privacy: .public) ref \(transmission.ref ?? "-", privacy: .public), \(transmission.photos ?? 0) photos")
        if store.contains(id: tid) {
            // Rendered before but the confirmation was lost: confirm again.
            try? await client.confirmPrinted(transmission: tid)
            Log.station.info("Transmission \(tid, privacy: .public) already saved; confirmed printed again")
            return
        }
        do {
            var photos: [String] = []
            for n in 0..<(transmission.photos ?? 0) {
                let (bytes, type) = try await client.photo(transmission: tid, index: n)
                photos.append("data:\(type ?? "image/jpeg");base64,\(bytes.base64EncodedString())")
            }
            let result = try await FaxRenderer.shared.render(transmission: raw, photos: photos, dots: config?.width ?? 384)
            let saved = try store.saveFax(
                id: tid, png: result.png, width: result.bitmap.width, height: result.bitmap.height,
                ref: transmission.ref, from: transmission.from, date: transmission.date)
            Log.station.info("Saved \(tid, privacy: .public) as \(saved.width)x\(saved.height) PNG")
            try await client.confirmPrinted(transmission: tid)
            Log.station.info("Confirmed \(tid, privacy: .public) printed")
            WidgetCenter.shared.reloadAllTimelines()
            arrive(saved)
        } catch {
            let reason = error.localizedDescription
            Log.station.error("Transmission \(tid, privacy: .public) failed: \(reason, privacy: .public)")
            do {
                try await client.reportFailed(transmission: tid, reason: reason)
                Log.station.info("Reported \(tid, privacy: .public) failed")
            } catch {
                Log.station.error("Could not report failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    // MARK: The roll

    /// Adds a saved fax to the roll and queues its arrival animation.
    func arrive(_ fax: SavedFax) {
        if !faxes.contains(where: { $0.id == fax.id }) { faxes.append(fax) }
        printQueue.append(fax)
        advancePrinting()
    }

    func advancePrinting() {
        guard printing == nil, !printQueue.isEmpty else { return }
        printing = printQueue.removeFirst()
    }

    func finishedPrinting() {
        printing = nil
        advancePrinting()
    }

    func reload() {
        faxes = store.listFaxes()
    }

    @ObservationIgnored private var imageCache: [String: UIImage] = [:]

    func image(for fax: SavedFax) -> UIImage? {
        if let cached = imageCache[fax.id] { return cached }
        let image = UIImage(contentsOfFile: store.imageURL(for: fax).path)
        imageCache[fax.id] = image
        return image
    }
}
