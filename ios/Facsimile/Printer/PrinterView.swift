import SwiftUI
import UIKit

/// Setup's Printer page: search, pick, print a test sheet, forget. One
/// printer per phone.
struct PrinterView: View {
    @Environment(Station.self) private var station
    @State private var message: String?
    @State private var testing = false

    var body: some View {
        let printer = station.printer
        Form {
            if let note = Self.radioNote(printer.radio) {
                Section {
                    Text(note)
                        .accessibilityIdentifier("printer-radio")
                }
            }
            if let chosen = printer.chosen {
                Section {
                    LabeledContent("PRINTER", value: chosen.name)
                    LabeledContent("MODEL", value: chosen.profile.label)
                    LabeledContent("CONNECTION", value: "LOW ENERGY")
                    LabeledContent("KIND", value: chosen.dialect?.label ?? "NOT KNOWN YET")
                    LabeledContent("STATUS", value: Self.statusText(printer.status))
                    Button("PRINT TEST SHEET") { Task { await printTest() } }
                        .disabled(!printer.isReady || testing)
                    Button("FORGET PRINTER", role: .destructive) {
                        station.forgetPrinter()
                        message = nil
                    }
                } footer: {
                    Text("FAXES THAT COME WHILE IT IS OFF PRINT WHEN IT TURNS ON, WITH FACSIMILE IN THE BACKGROUND TOO.")
                }
            }
            Section {
                ForEach(printer.found.filter { $0.id != printer.chosen?.id }) { found in
                    Button {
                        message = nil
                        printer.choose(found)
                    } label: {
                        HStack {
                            Text(found.name)
                                .foregroundStyle(found.likely ? Color.primary : Color.secondary)
                            Spacer()
                            if printer.trying == found.id { ProgressView() }
                        }
                    }
                    .disabled(printer.trying != nil)
                }
                if printer.scanning {
                    HStack {
                        Text("SEARCHING")
                        Spacer()
                        ProgressView()
                    }
                    .foregroundStyle(.secondary)
                } else {
                    Button("SEARCH") { printer.scan() }
                        .disabled(printer.radio != .on)
                }
            } header: {
                Text("NEARBY")
            } footer: {
                Text("A CTP500, A P1 OR ANOTHER CAT PRINTER. LIKELY PRINTERS ARE LISTED FIRST. TURN IT ON AND KEEP IT NEAR THIS PHONE. FAXES PRINT AS THEY ARRIVE.")
            }
            if let message = message ?? Self.failure(printer.status) {
                Section {
                    Text(message)
                        .accessibilityIdentifier("printer-message")
                }
            }
        }
        .font(.body.monospaced())
        .navigationTitle("PRINTER")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            printer.activate()
            if printer.chosen == nil { printer.scan() }
        }
        .onDisappear { printer.stopScan() }
    }

    private func printTest() async {
        testing = true
        message = nil
        defer { testing = false }
        do {
            guard let rows = TestSheet.rows(station: station.config) else { throw PrinterError.badImage }
            try await station.printer.print(rows)
        } catch {
            message = error.localizedDescription
        }
    }

    static func radioNote(_ radio: PrinterService.Radio) -> String? {
        switch radio {
        case .unknown, .on: nil
        case .unsupported: "BLUETOOTH IS NOT AVAILABLE ON THIS DEVICE."
        case .unauthorized: "FACSIMILE MAY NOT USE BLUETOOTH. ALLOW IT IN SETTINGS."
        case .off: "BLUETOOTH IS OFF."
        }
    }

    static func statusText(_ status: PrinterService.Status) -> String {
        switch status {
        case .idle: "NOT CONNECTED"
        case .waiting: "NOT IN RANGE"
        case .connecting: "CONNECTING"
        case .ready: "READY"
        case .printing: "PRINTING"
        case .failed: "NOT CONNECTED"
        }
    }

    static func failure(_ status: PrinterService.Status) -> String? {
        if case .failed(let text) = status { text } else { nil }
    }
}

/// The test sheet: the station, the date, and a few patterns that show
/// whether every dot of the head prints.
enum TestSheet {
    @MainActor
    static func rows(station: StationConfig?) -> PrintRows? {
        let width = CGFloat(PrintRows.dots)
        let height: CGFloat = 232
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).image { ctx in
            let c = ctx.cgContext
            UIColor.white.setFill()
            c.fill(CGRect(x: 0, y: 0, width: width, height: height))
            UIColor.black.setFill()
            // A full-width bar, then ticks every 8 dots and a checker.
            c.fill(CGRect(x: 0, y: 0, width: width, height: 16))
            for x in stride(from: 0, to: Int(width), by: 8) {
                c.fill(CGRect(x: CGFloat(x), y: 24, width: 1, height: x % 64 == 0 ? 16 : 8))
            }
            for y in 0..<8 {
                for x in stride(from: y % 2, to: Int(width), by: 2) {
                    c.fill(CGRect(x: CGFloat(x), y: CGFloat(48 + y), width: 1, height: 1))
                }
            }
            let big = UIFont.monospacedSystemFont(ofSize: 30, weight: .bold)
            let small = UIFont.monospacedSystemFont(ofSize: 18, weight: .regular)
            let attrs: (UIFont) -> [NSAttributedString.Key: Any] = { [.font: $0, .foregroundColor: UIColor.black] }
            ("FACSIMILE" as NSString).draw(at: CGPoint(x: 0, y: 68), withAttributes: attrs(big))
            ("PRINTER TEST" as NSString).draw(at: CGPoint(x: 0, y: 108), withAttributes: attrs(small))
            var lines: [String] = []
            if let station {
                lines.append(station.name.uppercased())
                lines.append(PhoneNumber.display(station.number))
            }
            lines.append(Date().formatted(.iso8601.year().month().day().dateSeparator(.dash)))
            for (i, line) in lines.enumerated() {
                (line as NSString).draw(at: CGPoint(x: 0, y: 140 + CGFloat(i) * 24), withAttributes: attrs(small))
            }
            c.fill(CGRect(x: 0, y: height - 8, width: width, height: 8))
        }
        guard let cg = image.cgImage else { return nil }
        return PrintRows(image: cg)
    }
}
