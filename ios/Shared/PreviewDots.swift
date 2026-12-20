import Foundation

/// The dots across the FAX sheet's previews: the drawn form pages and each
/// attached photo. They are drawn as the default machine prints them: at
/// the default printer's width (576 for an NT-861, TM-m30III or 80 mm
/// ESC/POS printer, 512 for an M02S, 384 for one that speaks the cat
/// dialect), or at the machine's own width when the default is ON SCREEN or
/// there is no printer. The roll, print jobs and what is sent do not follow
/// it.
enum PreviewDots {
    /// `printer`: the default printer's dots, nil for ON SCREEN or no
    /// printer. `machine`: this phone's machine, nil before setup.
    static func of(printer: Int?, machine: MachineConfig?) -> Int {
        if let printer, printer > 0 { return printer }
        if let width = machine?.width, width > 0 { return width }
        return 384
    }
}

/// The default printer as the app writes it to the app group: the share
/// extension cannot read the app's own settings. No file: ON SCREEN, or no
/// printer.
struct DefaultPrinter: Codable, Sendable, Equatable {
    var id: UUID
    var dots: Int
}

extension FaxStore {
    var defaultPrinterURL: URL { root.appendingPathComponent("default-printer.json") }

    func loadDefaultPrinter() -> DefaultPrinter? {
        guard let data = try? Data(contentsOf: defaultPrinterURL) else { return nil }
        return try? JSONDecoder().decode(DefaultPrinter.self, from: data)
    }

    /// Writes the default printer, or removes the file for ON SCREEN (nil).
    /// Unchanged, nothing is written.
    func saveDefaultPrinter(_ printer: DefaultPrinter?) {
        guard printer != loadDefaultPrinter() else { return }
        do {
            if let printer {
                try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                try JSONEncoder().encode(printer).write(to: defaultPrinterURL, options: .atomic)
            } else {
                try FileManager.default.removeItem(at: defaultPrinterURL)
            }
        } catch {
            Log.store.error("Could not save the default printer: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// The dots the FAX sheet draws its previews at (`PreviewDots`).
    func previewDots() -> Int {
        PreviewDots.of(printer: loadDefaultPrinter()?.dots, machine: loadConfig())
    }
}
