import Foundation
import OSLog

/// The app group the app, the widget and the share extension share.
enum AppGroup {
    static let id = "group.com.artifact.facsimile"
}

/// Loggers for the three targets. Read them with
/// `xcrun simctl spawn <udid> log show --predicate 'subsystem == "com.artifact.facsimile"'`.
enum Log {
    static let subsystem = "com.artifact.facsimile"
    static let machine = Logger(subsystem: subsystem, category: "machine")
    static let render = Logger(subsystem: subsystem, category: "render")
    static let api = Logger(subsystem: subsystem, category: "api")
    static let store = Logger(subsystem: subsystem, category: "store")
    static let share = Logger(subsystem: subsystem, category: "share")
    static let widget = Logger(subsystem: subsystem, category: "widget")
    static let debug = Logger(subsystem: subsystem, category: "debug")
}

/// A name and a number, as the server puts them in a transmission.
struct Party: Codable, Sendable, Hashable {
    var name: String?
    var number: String?
    /// The sender's handle, for replying (deep-links plan). Absent from
    /// transmissions sent before handles existed.
    var handle: String?
}

/// A transmission as `GET /v1/machines/{id}/poll` returns it. Only the fields
/// the app reads are decoded; the renderer gets the raw JSON object.
struct Transmission: Codable, Sendable {
    var id: String
    var ref: String?
    var from: Party?
    var to: Party?
    var date: String?
    var html: String
    var photos: Int?
}

/// This phone's machine, saved in the app group so the share extension can
/// send with the same token.
struct MachineConfig: Codable, Sendable, Equatable {
    var server: String
    var name: String
    var number: String
    var machineID: String?
    var token: String?
    var width: Int = 384
    /// This address's handle, from the claim. Nil for a machine claimed
    /// before handles existed.
    var handle: String?

    var isRegistered: Bool { machineID != nil && token != nil }

    /// Configs saved before machines were called machines have `stationID`;
    /// the key on disk keeps that name so they still load.
    enum CodingKeys: String, CodingKey {
        case server, name, number, token, width, handle
        case machineID = "stationID"
    }

    /// The simulator talks to `npm run dev` on the Mac; a phone talks to
    /// the deployed Worker.
    #if targetEnvironment(simulator)
    static let defaultServer = "http://localhost:8791"
    #else
    static let defaultServer = "https://facsimile.fyi"
    #endif
}

/// A fax this phone received and rendered. The PNG lies beside this record.
struct SavedFax: Codable, Sendable, Identifiable, Equatable {
    var id: String
    var ref: String?
    var from: Party?
    var date: String?
    var width: Int
    var height: Int
    var receivedAt: Date
    var file: String
}

/// The forms the share extension offers. The raw value is `data-form`.
enum FaxForm: String, CaseIterable, Sendable, Identifiable {
    case none
    case standard
    case addressed
    case stamp

    var id: String { rawValue }

    /// The value for `data-form`, or nil for a sheet with no form.
    var dataForm: String? { self == .none ? nil : rawValue }

    var label: String {
        switch self {
        case .none: "NONE"
        case .standard: "STANDARD"
        case .addressed: "ADDRESSED"
        case .stamp: "STAMP"
        }
    }
}
