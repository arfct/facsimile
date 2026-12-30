import Foundation

/// The dots across a sheet as the phone shows it. A resolution is named for
/// its scale of the 192-unit sheet (docs/design/cover-sheets.md, "Units and
/// scale"): SD is 2x and HD is 3x. LD, 1x, is not shown on a phone. What is
/// sent and what a printer prints do not follow it.
enum PreviewDots {
    static let sd = 384
    static let hd = 576
}

/// HD PREVIEWS, off unless turned on. Kept as a file in the app group: the
/// share extension cannot read the app's own settings.
extension FaxStore {
    var hdPreviewsURL: URL { root.appendingPathComponent("hd-previews") }

    var hdPreviews: Bool { FileManager.default.fileExists(atPath: hdPreviewsURL.path) }

    func saveHDPreviews(_ on: Bool) {
        guard on != hdPreviews else { return }
        do {
            if on {
                try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                try Data().write(to: hdPreviewsURL)
            } else {
                try FileManager.default.removeItem(at: hdPreviewsURL)
            }
        } catch {
            Log.store.error("Could not save HD PREVIEWS: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// The dots the FAX sheet draws its pages and photos at.
    var previewDots: Int { hdPreviews ? PreviewDots.hd : PreviewDots.sd }
}
