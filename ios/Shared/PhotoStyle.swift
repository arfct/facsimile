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

/// How one attached photo turns into dots: its method, and whether its levels
/// are stretched first. A new photo is DBS with levels off.
struct PhotoStyle: Hashable, Sendable {
    var method: Dither.Method = .dbs
    var levels = false

    /// The `img` attributes after `src`: ` data-dither="dbs"`, and
    /// ` data-levels` when levels are on.
    var attributes: String {
        " data-dither=\"\(method.rawValue)\"" + (levels ? " data-levels" : "")
    }
}
