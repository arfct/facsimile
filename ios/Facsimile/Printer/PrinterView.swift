import SwiftUI
import UIKit

/// Setup's Printer page: each printer added, with its model, kind, status,
/// an ON switch, a test sheet and REMOVE; SEARCH adds another. Each fax
/// prints on every printer that is on.
struct PrinterView: View {
    @Environment(Machine.self) private var machine
    @State private var message: String?
    @State private var testing: UUID?

    var body: some View {
        let printer = machine.printer
        Form {
            if let note = Self.radioNote(printer.radio) {
                Section {
                    Text(note)
                        .accessibilityIdentifier("printer-radio")
                }
            }
            if printer.printers.isEmpty {
                Section {
                    Text("NO PRINTER. A RECEIPT PRINTER PRINTS EACH FAX AS IT COMES IN.")
                }
            }
            ForEach(Array(printer.printers.enumerated()), id: \.element.id) { i, p in
                let status = printer.status(of: p.id)
                let waiting = machine.queues.of(p.id).count
                Section {
                    Toggle("PRINTS FAXES", isOn: Binding(get: { p.enabled }, set: { machine.setPrinterEnabled(p.id, $0) }))
                        .accessibilityIdentifier("printer-\(i)-on")
                    LabeledContent("MODEL", value: p.profile.label)
                    LabeledContent("CONNECTION", value: "LOW ENERGY")
                    LabeledContent("KIND", value: p.dialect?.label ?? "NOT KNOWN YET")
                    LabeledContent("STATUS", value: Self.statusText(status, enabled: p.enabled, waiting: waiting))
                        .accessibilityIdentifier("printer-\(i)-status")
                    if p.profile.storesBands {
                        Toggle("STORE THEN PRINT", isOn: Binding(get: { p.storeBands }, set: { printer.setStoreBands(p.id, $0) }))
                            .accessibilityIdentifier("printer-\(i)-bands")
                    }
                    Button("PRINT TEST SHEET") { Task { await printTest(p.id) } }
                        .disabled(status != .ready || testing != nil)
                    Button("REMOVE", role: .destructive) {
                        machine.removePrinter(p.id)
                        message = nil
                    }
                    .accessibilityIdentifier("printer-\(i)-remove")
                } header: {
                    Text(p.name.uppercased())
                } footer: {
                    if let failure = Self.failure(status), p.enabled { Text(failure) }
                }
            }
            Section {
                ForEach(printer.found.filter { f in printer.printer(f.id) == nil }) { found in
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
                        .accessibilityIdentifier("printer-search")
                }
            } header: {
                Text(printer.printers.isEmpty ? "NEARBY" : "ADD A PRINTER")
            } footer: {
                Text(printer.printers.count > 1
                     ? "EACH FAX PRINTS ON EVERY PRINTER THAT IS ON. FAXES THAT COME WHILE ONE IS OFF PRINT WHEN IT TURNS ON, WITH FACSIMILE IN THE BACKGROUND TOO."
                     : "A CTP500, A P1, AN M02 OR A NETUM. LIKELY PRINTERS ARE LISTED FIRST. TURN IT ON AND KEEP IT NEAR THIS PHONE. FAXES PRINT AS THEY ARRIVE.")
            }
            if let message {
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
            if printer.printers.isEmpty { printer.scan() }
        }
        .onDisappear { printer.stopScan() }
    }

    private func printTest(_ id: UUID) async {
        testing = id
        message = nil
        defer { testing = nil }
        do {
            guard let rows = TestSheet.rows(machine: machine.config) else { throw PrinterError.badImage }
            try await machine.printer.print(rows, on: id)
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

    static func statusText(_ status: PrinterService.Status, enabled: Bool = true, waiting: Int = 0) -> String {
        if !enabled { return "OFF" }
        let text = statusText(status)
        if waiting > 0, status != .printing { return "\(text), \(waiting) WAITING" }
        return text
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

/// The test sheet: the machine, the date, and a few patterns that show
/// whether every dot of the head prints.
enum TestSheet {
    @MainActor
    static func rows(machine: MachineConfig?) -> PrintRows? {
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
            if let machine {
                lines.append(machine.name.uppercased())
                lines.append(PhoneNumber.display(machine.number))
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
