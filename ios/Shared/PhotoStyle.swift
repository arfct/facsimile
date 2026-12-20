import Foundation

/// Photo dithering (docs/plans/2026-12-13-photo-dithering.md). The methods
/// are here, in `Shared/`, because the payload names them; the dithering
/// itself is `ShareUI/Dither.swift`, a port of `server/public/render/dither.js`.
enum Dither {
    /// In the order the FAX sheet's preview swipes through them; the first is
    /// the default for a new photo. The raw values are `dither.js`'s
    /// `METHODS` and `server/src/allow.json`'s `dither` list.
    enum Method: String, CaseIterable, Identifiable, Hashable, Sendable {
        case atkinson
        case dbs
        case floydSteinberg = "floyd-steinberg"
        case bayer
        case halftone
        case threshold
        case vonB = "von-b"

        var id: String { rawValue }

        /// The name the FAX sheet shows, in its uppercase monospace.
        var displayName: String {
            switch self {
            case .atkinson: "ATKINSON"
            case .dbs: "DBS"
            case .floydSteinberg: "FLOYD–STEINBERG"
            case .bayer: "BAYER"
            case .halftone: "HALFTONE"
            case .threshold: "THRESHOLD"
            case .vonB: "VON B"
            }
        }
    }
}

/// How one attached photo turns into dots: its method and two options
/// (photo-dithering plan, "Options"). A new photo is Atkinson with every option off.
struct PhotoStyle: Hashable, Sendable {
    var method: Dither.Method = .atkinson
    /// AUTO LEVELS: stretch the darkest 1% to black and the lightest to white.
    var levels = false
    /// HIGH CONTRAST: an S-curve sends below 64 to black and above 192 to white.
    var contrast = false

    /// The `img` attributes after `src`: ` data-dither="atkinson"`, then
    /// ` data-levels` and ` data-contrast` for each option on.
    var attributes: String {
        " data-dither=\"\(method.rawValue)\""
            + (levels ? " data-levels" : "")
            + (contrast ? " data-contrast" : "")
    }

    /// The options on, for a label: "LEVELS", "CONTRAST".
    var optionNames: [String] {
        [levels ? "LEVELS" : nil, contrast ? "CONTRAST" : nil].compactMap { $0 }
    }
}
