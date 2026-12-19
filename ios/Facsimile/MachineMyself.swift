import Foundation

/// The compose sheet prints MYSELF faxes on this phone through the machine.
extension Machine: PhonePrinters {
    var localPrinters: [LocalPrinter] { printer.printers.map(\.local) }

    /// Clearly valid printers only: a Bluetooth device whose name is a model
    /// the app knows or that advertises a printer service, and a network
    /// host that answered the ESC/POS status probe.
    var nearbyPrinters: [NearbyPrinter] {
        let bluetooth = printer.found.filter(PrinterService.isClearlyPrinter).map { f in
            NearbyPrinter(source: .bluetooth(f.id), name: CatProtocol.Profile.modelName(advertised: f.name) ?? f.name,
                          detail: "BLUETOOTH · " + f.match.profile.label)
        }
        let network = printer.netFound.filter(PrinterService.isClearlyPrinter).map { p in
            NearbyPrinter(source: .network(p.address), name: NetPrinter.name(for: p.profile), detail: p.address)
        }
        return bluetooth + network
    }

    var searchingNearby: Bool { printer.scanning || printer.netSearching }

    /// ADD MACHINE's Bluetooth scan and network search, while the list is
    /// open.
    func startNearby() {
        #if DEBUG
        // FACSIMILE_MYSELF_NEARBY=name,…;address,… fakes both results.
        if let fake = ProcessInfo.processInfo.environment["FACSIMILE_MYSELF_NEARBY"] {
            let parts = fake.split(separator: ";", omittingEmptySubsequences: false).map(String.init)
            printer.debugFound(parts[0].split(separator: ",").map(String.init))
            printer.debugNetFound(parts.count > 1 ? parts[1].split(separator: ",").map(String.init) : [])
            return
        }
        #endif
        printer.scan()
        _ = printer.searchNetwork()
    }

    func stopNearby() {
        printer.stopScan()
        printer.stopNetworkSearch()
    }

    func keep(_ fax: SavedFax) { arrive(fax) }
}
