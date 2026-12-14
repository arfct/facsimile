import Foundation

/// Photo dithering (docs/plans/2026-12-13-photo-dithering.md). The methods
/// are here, in `Shared/`, because the payload names them; the dithering
/// itself is `ShareUI/Dither.swift`, a port of `server/public/render/dither.js`.
enum Dither {
    /// In the order the FAX sheet's preview swipes through them; the first is
    /// the default for a new photo. The raw values are `dither.js`'s
    /// `METHODS` and `server/src/allow.json`'s `dither` list.
    enum Method: String, CaseIterable, Identifiable, Hashable, Sendable {
        case dbs
        case floydSteinberg = "floyd-steinberg"
        case atkinson
        case bayer
        case halftone

        var id: String { rawValue }

        /// The name the FAX sheet shows, in its uppercase monospace.
        var displayName: String {
            switch self {
            case .dbs: "DBS"
            case .floydSteinberg: "FLOYD–STEINBERG"
            case .atkinson: "ATKINSON"
            case .bayer: "BAYER"
            case .halftone: "HALFTONE"
            }
        }
    }
}

/// How one attached photo turns into dots: its method and three options
/// (photo-dithering plan, "Options"). A new photo is DBS with every option off.
struct PhotoStyle: Hashable, Sendable {
    var method: Dither.Method = .dbs
    /// AUTO LEVELS: stretch the darkest 1% to black and the lightest to white.
    var levels = false
    /// HIGH CONTRAST: an S-curve sends below 64 to black and above 192 to white.
    var contrast = false
    /// STANDARD MODE: pairs of rows dithered as one and printed twice.
    var standard = false

    /// The `img` attributes after `src`: ` data-dither="dbs"`, then
    /// ` data-levels`, ` data-contrast` and ` data-standard` for each option on.
    var attributes: String {
        " data-dither=\"\(method.rawValue)\""
            + (levels ? " data-levels" : "")
            + (contrast ? " data-contrast" : "")
            + (standard ? " data-standard" : "")
    }

    /// The options on, for a label: "LEVELS", "CONTRAST", "STANDARD".
    var optionNames: [String] {
        [levels ? "LEVELS" : nil, contrast ? "CONTRAST" : nil, standard ? "STANDARD" : nil].compactMap { $0 }
    }
}
