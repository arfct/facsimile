import SwiftUI
import UIKit

/// FAX NUMBER's MACHINES section: ON SCREEN (this phone's roll) first, then
/// each printer, the default marked, then the printers by server and the
/// paired e-reader; tapping one opens its page, ADD MACHINE adds one
/// (`AddMachineView`).
/// docs/plans/2026-12-13-fast-multi-printer.md, "Machines".
/// The on-screen machine's name: this device, as close to its kind as iOS
/// tells an app without the device-name entitlement (`THIS IPHONE`, `THIS IPAD`).
@MainActor
enum ThisDevice {
    static var name: String { "THIS \(UIDevice.current.model.uppercased())" }
}

struct MachinesSection: View {
    @Environment(Machine.self) private var machine

    var body: some View {
        let printer = machine.printer
        Section {
            NavigationLink(value: SetupView.Page.machine(nil)) {
                MachineRow(name: ThisDevice.name, brief: "VIRTUAL POCKET FAX", isDefault: printer.defaultMachine == nil)
            }
            .accessibilityIdentifier("machine-onscreen")
            ForEach(Array(printer.printers.enumerated()), id: \.element.id) { i, p in
                NavigationLink(value: SetupView.Page.machine(p.id)) {
                    MachineRow(name: p.displayName.uppercased(),
                               brief: MachineView.brief(p, status: printer.status(of: p.id), isDefault: printer.isDefault(p.id),
                                                        waiting: machine.jobs.count(on: p.id)),
                               isDefault: printer.isDefault(p.id))
                }
                .accessibilityIdentifier("machine-\(i)")
            }
            ForEach(Array(machine.serverPrinters.list.enumerated()), id: \.element.id) { i, p in
                NavigationLink(value: SetupView.Page.serverPrinter(p.id)) {
                    MachineRow(name: p.name.uppercased(), brief: "BY SERVER", status: machine.serverPrinters.status(p.id), isDefault: false)
                }
                .accessibilityIdentifier("server-printer-\(i)")
            }
            if machine.config?.reader == true {
                NavigationLink(value: SetupView.Page.reader) {
                    MachineRow(name: "CROSSPOINT E-READER", brief: "PAIRED", isDefault: false)
                }
                .accessibilityIdentifier("machine-reader")
            }
            NavigationLink(value: SetupView.Page.addMachine) {
                Text("ADD MACHINE")
                    .foregroundStyle(Color.accentColor)
            }
            .accessibilityIdentifier("machine-add")
        } header: {
            Text("FAX MACHINES")
        }
        .task { await machine.refreshServerPrinters() }
    }
}

private struct MachineRow: View {
    var name: String
    var brief: String
    var status: String? = nil
    var isDefault: Bool

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                Text(brief)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                if let status {
                    Text(status)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            if isDefault {
                Text("DEFAULT")
                    .font(.caption.monospaced())
                    .foregroundStyle(Color.accentColor)
            }
        }
    }
}

/// One machine's page. ON SCREEN (`id` nil): what it is and MAKE DEFAULT. A
/// printer: DEFAULT, PRINTS FAXES, model, connection, kind, status,
/// ROTATE; MORE SETTINGS for a receipt printer (CUT, BEEP) and where the
/// model takes it STORE THEN PRINT; MAKE DEFAULT, PRINT TEST SHEET and REMOVE.
struct MachineView: View {
    @Environment(Machine.self) private var machine
    @Environment(\.dismiss) private var dismiss
    var id: UUID?
    @State private var message: String?
    @State private var testing = false

    var body: some View {
        let printer = machine.printer
        Form {
            if let id, let p = printer.printer(id) {
                printerPage(p)
            } else {
                Section {
                    LabeledContent("DEFAULT", value: printer.defaultMachine == nil ? "YES" : "NO")
                        .accessibilityIdentifier("machine-default")
                    if printer.defaultMachine != nil {
                        Button("MAKE DEFAULT") { printer.setDefault(nil) }
                            .accessibilityIdentifier("machine-make-default")
                    }
                } header: {
                    Text("THE ROLL ON \(ThisDevice.name)'S SCREEN. IT SHOWS EVERY FAX.")
                } footer: {
                    Text("AS THE DEFAULT, FAXES ARE SHOWN, NOT PRINTED. THE NEAREST PRINTER WITH PRINTS FAXES ON STILL PRINTS THEM.")
                }
            }
        }
        .font(.body.monospaced())
        .navigationTitle(id.flatMap { printer.printer($0)?.displayName.uppercased() } ?? ThisDevice.name)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            guard let id, let p = printer.printer(id) else { return }
            if p.isNetwork { printer.checkNetwork(id) } else { printer.activate() }
        }
    }

    @ViewBuilder private func printerPage(_ p: PrinterChoice) -> some View {
        let printer = machine.printer
        let status = printer.status(of: p.id)
        let waiting = machine.jobs.count(on: p.id)
        let isDefault = printer.isDefault(p.id)
        if p.isNetwork, printer.localNetworkDenied {
            Section { Text(Self.localNetworkNote).accessibilityIdentifier("printer-local-network") }
        } else if !p.isNetwork, let note = Self.radioNote(printer.radio) {
            Section {
                Text(note)
                    .accessibilityIdentifier("printer-radio")
            }
        }
        Section {
            LabeledContent("DEFAULT", value: isDefault ? "YES" : "NO")
                .accessibilityIdentifier("machine-default")
            if isDefault {
                LabeledContent("PRINTS FAXES", value: "YES")
            } else {
                Toggle("PRINTS FAXES", isOn: Binding(get: { p.enabled }, set: { machine.setPrinterEnabled(p.id, $0) }))
                    .accessibilityIdentifier("machine-on")
            }
            LabeledContent("MODEL", value: p.profile.label)
            if p.isNetwork {
                NavigationLink {
                    AddressView(id: p.id)
                } label: {
                    LabeledContent("ADDRESS", value: (p.address ?? "-").uppercased())
                }
                .accessibilityIdentifier("machine-address")
            }
            LabeledContent("CONNECTION", value: p.transport.label)
                .accessibilityIdentifier("machine-connection")
            if !p.isNetwork {
                LabeledContent("KIND", value: p.dialect?.label ?? "NOT KNOWN YET")
            }
            LabeledContent("STATUS", value: Self.statusText(status, enabled: p.enabled || isDefault, waiting: waiting, network: p.isNetwork))
                .accessibilityIdentifier("machine-status")
        } footer: {
            if p.isNetwork {
                Text("PRINTS OVER WI-FI ON PORT 9100 WHILE THE APP RUNS: OPEN, OR CHECKING FOR FAXES IN THE BACKGROUND.")
            } else if let failure = Self.failure(status), p.enabled { Text(failure) }
        }
        Section {
            Toggle("ROTATE", isOn: Binding(get: { p.rotate }, set: { printer.setRotate(p.id, $0) }))
                .accessibilityIdentifier("machine-rotate")
        } footer: {
            Text("ROTATE PRINTS THE FAX UPSIDE DOWN, SO ITS BOTTOM COMES OUT FIRST.")
        }
        if p.profile.isReceipt || p.profile.storesBands {
            Section {
                if p.profile.isReceipt {
                    Toggle("CUT", isOn: Binding(get: { p.cut }, set: { printer.setCut(p.id, $0) }))
                        .accessibilityIdentifier("machine-cut")
                    if p.profile.beeps {
                        Toggle("BEEP", isOn: Binding(get: { p.beep }, set: { printer.setBeep(p.id, $0) }))
                            .accessibilityIdentifier("machine-beep")
                    }
                }
                if p.profile.storesBands {
                    Toggle("STORE THEN PRINT", isOn: Binding(get: { p.storeBands }, set: { printer.setStoreBands(p.id, $0) }))
                        .accessibilityIdentifier("machine-bands")
                }
            } header: {
                Text("MORE SETTINGS")
            } footer: {
                Text(Self.moreSettingsNote(p.profile))
            }
        }
        #if DEBUG
        if p.profile.isReceipt {
            Section {
                ForEach(BufferTest.allCases) { test in
                    Button(test.label) { Task { await runBufferTest(test, on: p.id) } }
                        .disabled((p.isNetwork ? status == .printing : status != .ready) || testing)
                        .accessibilityIdentifier("machine-buffer-\(test.rawValue)")
                }
            } header: {
                Text("BUFFER TEST")
            } footer: {
                Text("DEBUG BUILDS. EACH TEST SENDS TWO STORED BANDS OF ONE SIZE UP TO 48 KB, WITH A BAR AT THE TOP OF EACH AND AT THE END. FROM 64 KB, ONE BAND. ONE BURST A BAND AND END: THE PRINTER HOLDS A BAND THAT SIZE. MORE BURSTS: IT DOES NOT.")
            }
        }
        #endif
        Section {
            if !isDefault {
                Button("MAKE DEFAULT") { printer.setDefault(p.id) }
                    .accessibilityIdentifier("machine-make-default")
            }
            Button("PRINT TEST SHEET") { Task { await printTest(p.id) } }
                .disabled((p.isNetwork ? status == .printing : status != .ready) || testing)
                .accessibilityIdentifier("machine-test")
            if p.isNetwork {
                Button("CHECK") { printer.checkNetwork(p.id) }
                    .disabled(status == .connecting || status == .printing)
                    .accessibilityIdentifier("machine-check")
            }
            Button("REMOVE", role: .destructive) {
                machine.removePrinter(p.id)
                dismiss()
            }
            .accessibilityIdentifier("machine-remove")
        }
        if let message {
            Section {
                Text(message)
                    .accessibilityIdentifier("printer-message")
            }
        }
    }

    #if DEBUG
    private func runBufferTest(_ test: BufferTest, on id: UUID) async {
        testing = true
        message = nil
        defer { testing = false }
        do {
            let seconds = try await machine.printer.sendRaw(test.job, on: id)
            message = "\(test.label): SENT \(test.job.count) BYTES IN \(String(format: "%.1f", seconds)) S"
        } catch {
            message = "\(test.label): \(error.localizedDescription)"
        }
    }
    #endif

    private func printTest(_ id: UUID) async {
        testing = true
        message = nil
        defer { testing = false }
        do {
            let dots = machine.printer.printer(id)?.printDots ?? PrintRows.dots
            guard let rows = TestSheet.rows(machine: machine.config, dots: dots) else { throw PrinterError.badImage }
            try await machine.printer.print(rows, on: id)
        } catch {
            message = error.localizedDescription
        }
    }

    /// A printer's row under its name in MACHINES: its model, then OFF or how it is.
    static func brief(_ p: PrinterChoice, status: PrinterService.Status, isDefault: Bool, waiting: Int) -> String {
        "\(p.profile.label), \(statusText(status, enabled: p.enabled || isDefault, waiting: waiting, network: p.isNetwork))"
    }

    /// Under MORE SETTINGS: what CUT, BEEP and STORE THEN PRINT do.
    static func moreSettingsNote(_ profile: CatProtocol.Profile) -> String {
        var lines: [String] = []
        if profile.isReceipt { lines.append("CUT CUTS THE PAPER AFTER EACH FAX.") }
        if profile.beeps { lines.append("BEEP SOUNDS THE PRINTER AFTER EACH FAX.") }
        if profile.storesBands { lines.append("STORE THEN PRINT SENDS EACH PART OF THE FAX BEFORE PRINTING IT, SO THE PAPER MOVES WITHOUT STOPPING.") }
        return lines.joined(separator: " ")
    }

    static let localNetworkNote = "FACSIMILE MAY NOT USE THE LOCAL NETWORK. ALLOW IT IN SETTINGS, PRIVACY, LOCAL NETWORK."

    static func radioNote(_ radio: PrinterService.Radio) -> String? {
        switch radio {
        case .unknown, .on: nil
        case .unsupported: "BLUETOOTH IS NOT AVAILABLE ON THIS DEVICE."
        case .unauthorized: "FACSIMILE MAY NOT USE BLUETOOTH. ALLOW IT IN SETTINGS."
        case .off: "BLUETOOTH IS OFF."
        }
    }

    static func statusText(_ status: PrinterService.Status, enabled: Bool = true, waiting: Int = 0, network: Bool = false) -> String {
        if !enabled { return "OFF" }
        let text = network ? networkStatusText(status) : statusText(status)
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

    /// A network printer has no standing connection: READY is its last
    /// answer, ONLINE.
    static func networkStatusText(_ status: PrinterService.Status) -> String {
        switch status {
        case .idle: "NOT CHECKED"
        case .waiting: "NO ANSWER"
        case .connecting: "CHECKING"
        case .ready: "ONLINE"
        case .printing: "PRINTING"
        case .failed(let text): text == "OFFLINE" ? "OFFLINE" : "NOT ALLOWED"
        }
    }

    static func failure(_ status: PrinterService.Status) -> String? {
        if case .failed(let text) = status { text } else { nil }
    }
}

/// ADD MACHINE: ADD CROSSPOINT E-READER and ADD BY SERVER, then a search for
/// printers nearby; the page closes once one is added.
struct AddMachineView: View {
    @Environment(Machine.self) private var machine
    @Environment(\.dismiss) private var dismiss
    @State private var before = 0
    @State private var showOthers = false

    var body: some View {
        let printer = machine.printer
        let fresh = printer.found.filter { f in printer.printer(f.id) == nil }
        let likely = fresh.filter(\.likely)
        let others = fresh.filter { !$0.likely }
        Form {
            Section {
                // One reader per machine: a paired one is in the list, and its page pairs another.
                if machine.config?.reader != true {
                    NavigationLink("ADD CROSSPOINT E-READER", value: SetupView.Page.reader)
                        .accessibilityIdentifier("machine-add-reader")
                }
                NavigationLink("ADD BY SERVER", value: SetupView.Page.addByServer)
                    .accessibilityIdentifier("machine-add-by-server")
            }
            if let note = MachineView.radioNote(printer.radio) {
                Section {
                    Text(note)
                        .accessibilityIdentifier("printer-radio")
                }
            }
            Section {
                ForEach(likely) { foundRow($0) }
                if likely.isEmpty, !printer.scanning, printer.radio == .on {
                    Text("NO PRINTER FOUND. IS IT ON?")
                        .foregroundStyle(.secondary)
                }
                if !others.isEmpty {
                    Button(showOthers ? "HIDE OTHER DEVICES" : "SHOW \(others.count) OTHER DEVICES") { showOthers.toggle() }
                        .accessibilityIdentifier("printer-others")
                    if showOthers {
                        ForEach(others) { foundRow($0) }
                    }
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
                Text("NEARBY")
            } footer: {
                Text("A CTP500, A P1, AN M02 OR A NETUM. PRINTERS OF A KNOWN MODEL ARE LISTED FIRST, THEN OTHER LIKELY PRINTERS. TURN IT ON AND KEEP IT NEAR THIS PHONE.")
            }
            NetworkSection()
        }
        .font(.body.monospaced())
        .navigationTitle("ADD MACHINE")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            before = printer.printers.count
            printer.activate()
            printer.scan()
        }
        .onDisappear { printer.stopScan() }
        .onChange(of: printer.printers.count) { _, count in
            if count > before { dismiss() }
        }
    }

    /// A device found nearby: its name, and under it the model where it is
    /// likely a printer.
    private func foundRow(_ found: PrinterService.Found) -> some View {
        let printer = machine.printer
        return Button {
            printer.choose(found)
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    let model = CatProtocol.Profile.modelName(advertised: found.name)
                    Text(model ?? found.name)
                        .foregroundStyle(found.likely ? Color.primary : Color.secondary)
                    // With a model name, the caption is the advertised name.
                    if let caption = model.map({ _ in found.name.uppercased() }) ?? found.match.caption {
                        Text(caption)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if printer.trying == found.id { ProgressView() }
            }
        }
        .disabled(printer.trying != nil)
        .accessibilityIdentifier("printer-found")
    }
}

/// ADD MACHINE's NETWORK: a search of this phone's Wi-Fi /24 for TCP 9100,
/// and an address typed in. docs/plans/2026-12-13-network-printers.md.
private struct NetworkSection: View {
    @Environment(Machine.self) private var machine
    @State private var address = ""
    @State private var asking = false
    @State private var problem: String?
    @State private var searched = false
    @State private var noWifi = false

    var body: some View {
        let printer = machine.printer
        let fresh = printer.netFound.filter { f in !printer.printers.contains { $0.isNetwork && $0.address == f.address } }
        Section {
            if printer.localNetworkDenied {
                Text(MachineView.localNetworkNote)
                    .accessibilityIdentifier("printer-local-network")
            }
            ForEach(fresh) { f in
                Button {
                    printer.addNetwork(f)
                } label: {
                    HStack {
                        Text(NetPrinter.name(for: f.profile))
                        Spacer()
                        Text(f.port == NetPrinter.port ? f.host : f.address).foregroundStyle(.secondary)
                    }
                }
                .accessibilityIdentifier("printer-net-found")
            }
            if printer.netSearching {
                Button {
                    printer.stopNetworkSearch()
                } label: {
                    HStack {
                        Text("SEARCHING, TAP TO STOP")
                        Spacer()
                        ProgressView()
                    }
                }
                .foregroundStyle(.secondary)
            } else {
                Button("SEARCH NETWORK") {
                    noWifi = !printer.searchNetwork()
                    searched = !noWifi
                }
                .accessibilityIdentifier("printer-net-search")
            }
            if noWifi { Text("CONNECT TO WI-FI TO SEARCH.") }
            if searched, !printer.netSearching, fresh.isEmpty, !printer.localNetworkDenied {
                Text("NOTHING FOUND ON PORT 9100. TRY THE ADDRESS.")
                    .foregroundStyle(.secondary)
            }
            TextField("ADDRESS, 10.0.5.35 OR HOST:PORT", text: $address)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .onSubmit { Task { await add() } }
                .accessibilityIdentifier("printer-net-address")
            Button {
                Task { await add() }
            } label: {
                HStack {
                    Text(asking ? "ASKING" : "ADD")
                    if asking { Spacer(); ProgressView() }
                }
            }
            .disabled(address.trimmingCharacters(in: .whitespaces).isEmpty || asking)
            .accessibilityIdentifier("printer-net-add")
            if let problem {
                Text(problem)
                    .accessibilityIdentifier("printer-net-problem")
            }
        } header: {
            Text("NETWORK")
        } footer: {
            Text("A PRINTER THAT TAKES ESC/POS ON PORT 9100, AS THE NETUM NT-861 DOES OVER ETHERNET.")
        }
        .onDisappear { printer.stopNetworkSearch() }
    }

    private func add() async {
        let printer = machine.printer
        problem = nil
        guard let a = NetPrinter.parseAddress(address) else {
            problem = PrinterError.notAnAddress.localizedDescription
            return
        }
        let full = NetPrinter.formatAddress(host: a.host, port: a.port)
        if printer.printers.contains(where: { $0.isNetwork && $0.address == full }) {
            problem = "ALREADY ADDED."
            return
        }
        asking = true
        defer { asking = false }
        do {
            let probe = try await printer.probe(address)
            printer.addNetwork(probe)
        } catch {
            problem = (error as? PrinterError).map {
                switch $0 {
                case .noPrinterAtAddress: "NO PRINTER AT \(full.uppercased())."
                case .standardPrinter(let m): "\(full.uppercased()) IS A STANDARD PRINTER (\(m.uppercased())). FACSIMILE PRINTS ON RECEIPT PRINTERS ONLY."
                default: $0.localizedDescription
                }
            }
                ?? error.localizedDescription
        }
    }
}

/// A network printer's ADDRESS, changed.
private struct AddressView: View {
    @Environment(Machine.self) private var machine
    @Environment(\.dismiss) private var dismiss
    var id: UUID
    @State private var text = ""
    @State private var refused = false

    var body: some View {
        Form {
            Section {
                TextField("10.0.5.35 OR HOST:PORT", text: $text)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .onSubmit(save)
                    .accessibilityIdentifier("machine-address-field")
                Button("SAVE", action: save)
                    .accessibilityIdentifier("machine-address-save")
            } footer: {
                Text(refused ? "NOT AN ADDRESS, OR ANOTHER PRINTER HAS IT." : "THE PRINTER'S IP ADDRESS OR NAME. PORT 9100 UNLESS GIVEN.")
            }
        }
        .font(.body.monospaced())
        .navigationTitle("ADDRESS")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { text = machine.printer.printer(id)?.address ?? "" }
    }

    private func save() {
        if machine.printer.setAddress(id, text) { dismiss() } else { refused = true }
    }
}

/// The test sheet: the machine, the date, and a few patterns that show
/// whether every dot of the head prints. Drawn `dots` wide, the printer's
/// own width, so every dot of a wider head is drawn, not scaled.
enum TestSheet {
    @MainActor
    static func rows(machine: MachineConfig?, dots: Int = PrintRows.dots) -> PrintRows? {
        let width = CGFloat(dots)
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
        return PrintRows(image: cg, width: dots)
    }
}
