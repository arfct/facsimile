import SwiftUI

/// What the app gives the compose sheet to print on this phone. The share
/// extension has none: it has no Bluetooth central and no printer links, so
/// a fax it draws for a printer waits for the app (`PendingPrint`).
@MainActor
protocol PhonePrinters: AnyObject {
    /// The printers in MACHINES, in the order added, on or off.
    var localPrinters: [LocalPrinter] { get }
    /// Clearly valid printers found by the scan and search running now.
    var nearbyPrinters: [NearbyPrinter] { get }
    var searchingNearby: Bool { get }
    /// Runs ADD MACHINE's Bluetooth scan and network search.
    func startNearby()
    func stopNearby()
    /// Puts a fax drawn here on the roll.
    func keep(_ fax: SavedFax)
    /// Prints a fax on the roll on one printer of this phone only, adding a
    /// nearby printer switched off first. Throws the printer's error.
    func printSelf(_ fax: SavedFax, on device: MyselfDevice) async throws
}

/// The devices MYSELF can print on (docs/plans/2026-12-19-print-to-myself.md,
/// decision 2): THIS PHONE, OTHER MACHINES of the account, and, in the app,
/// printers NEARBY, searched for while the list is open.
struct MyselfList: View {
    var config: MachineConfig?
    var phone: (any PhonePrinters)?
    var store: FaxStore
    var onPick: (MyselfDevice) -> Void

    @State private var machines: [OwnMachine] = []
    @State private var machinesFailed = false
    @State private var machinesLoaded = false

    var body: some View {
        let groups = Myself.groups(printers: phone?.localPrinters ?? store.loadLocalPrinters(),
                                   machines: machines, nearby: phone?.nearbyPrinters ?? [])
        List {
            Section("THIS PHONE") {
                ForEach(groups.phone) { row($0) }
            }
            Section {
                ForEach(groups.machines) { row($0) }
            } header: {
                Text("OTHER MACHINES")
            } footer: {
                if machinesFailed {
                    Text("OTHER MACHINES DID NOT LOAD.")
                } else if machinesLoaded, machines.isEmpty {
                    Text("NO OTHER MACHINES ON THIS ACCOUNT.")
                }
            }
            if let phone {
                Section {
                    ForEach(groups.nearby) { row($0) }
                } header: {
                    HStack(spacing: 6) {
                        Text("NEARBY")
                        if phone.searchingNearby { ProgressView().controlSize(.mini) }
                    }
                } footer: {
                    if groups.nearby.isEmpty {
                        Text(phone.searchingNearby ? "LOOKING FOR PRINTERS." : "NO NEW PRINTERS NEARBY.")
                    }
                }
            }
        }
        .font(.body.monospaced())
        .navigationTitle("MYSELF")
        .navigationBarTitleDisplayMode(.inline)
        .task { await loadMachines() }
        .onAppear { phone?.startNearby() }
        .onDisappear { phone?.stopNearby() }
    }

    private func loadMachines() async {
        guard !machinesLoaded else { return }
        #if DEBUG
        // FACSIMILE_MYSELF_MACHINES=1 lists made-up machines; =fail fails.
        switch ProcessInfo.processInfo.environment["FACSIMILE_MYSELF_MACHINES"] {
        case "1":
            machines = Myself.debugMachines
            machinesLoaded = true
            return
        case "fail":
            machinesFailed = true
            machinesLoaded = true
            return
        default: break
        }
        #endif
        guard let config, config.isRegistered, let client = APIClient(config: config) else {
            machinesLoaded = true
            return
        }
        do {
            machines = try await client.accountMachines()
            Log.share.info("MYSELF lists \(machines.count) other machines")
        } catch {
            machinesFailed = true
            Log.share.error("Account machines failed: \(error.localizedDescription, privacy: .public)")
        }
        machinesLoaded = true
    }

    private func row(_ d: MyselfDevice) -> some View {
        Button {
            onPick(d)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(d.name)
                    .font(.body.monospaced().weight(.semibold))
                if let caption = Self.caption(d) {
                    Text(caption)
                        .font(.footnote.monospaced())
                        .foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .combine)
        }
        .foregroundStyle(.primary)
    }

    /// Under the name: where the fax ends up.
    static func caption(_ d: MyselfDevice) -> String? {
        switch d {
        case .onScreen: "KEPT ON THE ROLL"
        case .printer(let p): (p.address ?? "BLUETOOTH") + (p.enabled ? "" : " · OFF")
        case .machine(let m): m.kindLabel
        case .nearby(let n): n.detail
        }
    }
}

#if DEBUG
extension Myself {
    /// Made up for screenshots (FACSIMILE_MYSELF_MACHINES=1).
    static let debugMachines = [
        OwnMachine(id: "fake-kitchen", name: "Kitchen", kind: "bridge", number: "+15105550142", seen: "2026-12-19T09:00:00Z"),
        OwnMachine(id: "fake-ipad", name: "Studio iPad", kind: "phone", number: "+15105550142", seen: "2026-12-18T17:30:00Z"),
    ]
}
#endif
