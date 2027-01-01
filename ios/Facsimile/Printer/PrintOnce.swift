import Foundation

/// How much of a job reached a printer before it ended.
enum PrintSent: String, Codable, Sendable {
    case nothing, part, all
}

/// One fax's print job, received or sent. docs/plans/2026-12-19-print-once-nearest.md,
/// docs/plans/2026-12-21-print-and-delete.md.
struct PrintJob: Codable, Equatable, Sendable {
    enum State: String, Codable, Sendable {
        case waiting, printing, printed, unconfirmed, failed
    }

    var state = State.waiting
    /// The printer it is on, was printed on, or is held for.
    var printer: UUID?
    var printerName: String?
    /// It may only print on `printer`: part of it is on that printer's paper.
    var held = false
    /// The person picked `printer` (PRINT TO, or MYSELF): it is never freed for
    /// another. Optional, so jobs saved before it still decode.
    /// docs/plans/2026-12-29-print-to-menu.md.
    var chosen: Bool?
    /// The last failure, short.
    var reason: String?
    /// When it printed.
    var at: Date?
    var tries = 0

    /// Still to print.
    var isOpen: Bool { state == .waiting || state == .printing }
}

/// Every fax's print job, by fax ID. A fax has one job, not one per printer.
struct PrintJobs: Codable, Equatable, Sendable {
    var jobs: [String: PrintJob] = [:]

    subscript(_ fax: String) -> PrintJob? { jobs[fax] }

    /// Faxes waiting for a printer or printing.
    var open: Set<String> { Set(jobs.filter { $0.value.isOpen }.keys) }
    var waitingCount: Int { jobs.values.count(where: { $0.state == .waiting }) }

    /// Queues a fax just received. One received before keeps its job.
    func received(_ fax: String) -> PrintJobs {
        guard jobs[fax] == nil else { return self }
        return with(fax, PrintJob())
    }

    /// PRINT from the fax's menu: a new job, on any printer. One printing now stays.
    func again(_ fax: String) -> PrintJobs {
        if jobs[fax]?.state == .printing { return self }
        return with(fax, PrintJob())
    }

    /// The one claim: a waiting job becomes this printer's. Nil when it is
    /// not waiting (another has it, or it is done), or is held for another.
    func claim(_ fax: String, on printer: UUID, name: String) -> PrintJobs? {
        guard var job = jobs[fax], job.state == .waiting, !job.held || job.printer == printer else { return nil }
        job.state = .printing
        job.printer = printer
        job.printerName = name
        return with(fax, job)
    }

    /// The claimed job ended; `error` nil when it printed.
    func settle(_ fax: String, sent: PrintSent, error: String?, permanent: Bool = false, now: Date = Date()) -> PrintJobs {
        guard var job = jobs[fax], job.state == .printing else { return self }
        job.tries += 1
        switch PrintOnce.outcome(sent: sent, failed: error != nil, permanent: permanent) {
        case .printed:
            job.state = .printed
            job.at = now
            job.reason = nil
            job.held = false
        case .unconfirmed:
            job.state = .unconfirmed
            job.at = now
            job.reason = error
            job.held = false
        case .retryHere:
            job.state = .waiting
            job.held = true
            job.reason = error
        case .retryAnywhere:
            job.state = .waiting
            job.held = job.chosen == true
            job.reason = error
        case .gaveUp:
            job.state = .failed
            job.held = false
            job.reason = error
        }
        return with(fax, job)
    }

    /// PRINT TO and MYSELF: the fax prints on this one printer, claimed now
    /// rather than left for the nearest, and held for it. Nil while it is printing.
    /// docs/plans/2026-12-19-print-to-myself.md.
    func claimOnly(_ fax: String, on printer: UUID, name: String) -> PrintJobs? {
        if jobs[fax]?.state == .printing { return nil }
        return with(fax, PrintJob(state: .printing, printer: printer, printerName: name, held: true, chosen: true))
    }

    /// A PRINT TO or MYSELF print ended. What is to print again waits for its printer
    /// alone while `keep` (the printer prints faxes); with the printer off,
    /// nothing waits and the job has failed.
    func settleOnly(_ fax: String, sent: PrintSent, error: String?, keep: Bool, permanent: Bool = false, now: Date = Date()) -> PrintJobs {
        var out = settle(fax, sent: sent, error: error, permanent: permanent, now: now)
        guard var job = out.jobs[fax], job.state == .waiting else { return out }
        if keep {
            job.held = true
        } else {
            job.state = .failed
            job.held = false
        }
        out.jobs[fax] = job
        return out
    }

    /// At launch: a job left printing was cut off with the app. How much of
    /// it went is not known, so it waits for the same printer.
    func recovered() -> PrintJobs {
        var out = self
        for (fax, job) in jobs where job.state == .printing {
            var j = job
            j.state = .waiting
            j.held = j.printer != nil
            j.reason = "CUT SHORT"
            out.jobs[fax] = j
        }
        return out
    }

    /// After a printer is turned off or removed, with the `printers` that
    /// still print faxes: what was held for one no longer among them is
    /// free, unless the person chose that printer, when it has failed. With
    /// none left, nothing waits. A job printing now is left to end.
    func released(keeping printers: Set<UUID>) -> PrintJobs {
        var out = self
        for (fax, job) in jobs where job.state == .waiting {
            if job.chosen == true, job.printer.map(printers.contains) != true {
                var j = job
                j.state = .failed
                j.held = false
                out.jobs[fax] = j
            } else if printers.isEmpty {
                out.jobs[fax] = nil
            } else if job.held, job.printer.map(printers.contains) != true {
                var j = job
                j.held = false
                out.jobs[fax] = j
            }
        }
        return out
    }

    /// Whether a fax waits for `printer` and no other.
    func holds(_ printer: UUID) -> Bool {
        jobs.values.contains { $0.state == .waiting && $0.held && $0.printer == printer }
    }

    /// When each printer last printed.
    var lastPrinted: [UUID: Date] {
        var out: [UUID: Date] = [:]
        for job in jobs.values {
            guard let p = job.printer, let at = job.at else { continue }
            out[p] = max(out[p] ?? .distantPast, at)
        }
        return out
    }

    /// Faxes `printer` may yet print: printing on it, held for it, or
    /// waiting for whichever printer is nearest.
    func count(on printer: UUID) -> Int {
        jobs.values.count(where: { $0.isOpen && ($0.printer == printer || ($0.state == .waiting && !$0.held)) })
    }

    /// Keeps the jobs of faxes still on the roll.
    /// The fax deleted from the roll: its job goes, unless it is printing,
    /// when DELETE is not offered (print-and-delete plan, decision 3).
    func deleted(_ fax: String) -> PrintJobs {
        guard let job = jobs[fax], job.state != .printing else { return self }
        var out = self
        out.jobs[fax] = nil
        return out
    }

    func kept(_ faxes: Set<String>) -> PrintJobs {
        PrintJobs(jobs: jobs.filter { faxes.contains($0.key) })
    }

    /// From one queue per printer: what waited for a printer that is on waits once.
    static func migrate(_ queues: PrintQueues, printers: [PrinterChoice]) -> PrintJobs {
        var out = PrintJobs()
        for fax in queues.unprinted(printers: printers) { out.jobs[fax] = PrintJob() }
        return out
    }

    private func with(_ fax: String, _ job: PrintJob) -> PrintJobs {
        var out = self
        out.jobs[fax] = job
        return out
    }
}

/// The rules of printing once on the nearest printer, free of the app so
/// they can be tested. docs/plans/2026-12-19-print-once-nearest.md.
enum PrintOnce {
    enum Outcome: Equatable {
        /// Sent whole and, where the printer says so, confirmed.
        case printed
        /// Sent whole; the printer did not confirm. Not sent again.
        case unconfirmed
        /// Part was sent: again on the same printer only.
        case retryHere
        /// Nothing was sent: again on any printer.
        case retryAnywhere
        /// Nothing was sent and it can never work.
        case gaveUp
    }

    static func outcome(sent: PrintSent, failed: Bool, permanent: Bool) -> Outcome {
        if !failed { return .printed }
        switch sent {
        case .all: return .unconfirmed
        case .part: return .retryHere
        case .nothing: return permanent ? .gaveUp : .retryAnywhere
        }
    }

    /// A printer as the ordering sees it.
    struct Candidate: Equatable {
        enum Link { case bluetooth, network }
        var id: UUID
        var link = Link.bluetooth
        /// Connected now (Bluetooth), or answered its last status check (network).
        var connected = true
        var rssi: Int?
        var isDefault = false
        var lastPrinted: Date?
    }

    /// Printers within this many dB of the strongest are equally near.
    static let nearBand = 10

    /// `candidates` (in the order added), nearest first: connected Bluetooth
    /// by signal, then network printers that answered, then those not yet
    /// connected; ties go to the default, then the last to print, then the
    /// first added.
    static func nearest(_ candidates: [Candidate]) -> [UUID] {
        let strongest = candidates.filter { $0.connected && $0.link == .bluetooth }.compactMap(\.rssi).max()
        func group(_ c: Candidate) -> Int {
            guard c.connected else { return 4 }
            guard c.link == .bluetooth else { return 3 }
            guard let rssi = c.rssi, let strongest else { return 2 }
            return strongest - rssi <= nearBand ? 0 : 1
        }
        return candidates.enumerated().sorted { a, b in
            let (x, y) = (a.element, b.element)
            let (gx, gy) = (group(x), group(y))
            if gx != gy { return gx < gy }
            if gx == 1, x.rssi != y.rssi { return (x.rssi ?? .min) > (y.rssi ?? .min) }
            if x.isDefault != y.isDefault { return x.isDefault }
            if x.lastPrinted != y.lastPrinted { return (x.lastPrinted ?? .distantPast) > (y.lastPrinted ?? .distantPast) }
            return a.offset < b.offset
        }.map(\.element.id)
    }

    /// The printer a waiting job goes to, of those available nearest first:
    /// its own when it is held, else the nearest.
    static func printer(for job: PrintJob, available: [UUID]) -> UUID? {
        guard job.state == .waiting else { return nil }
        if job.held, let p = job.printer { return available.contains(p) ? p : nil }
        return available.first
    }

    /// The printer PRINT names under it: the nearest available, else the only
    /// one that prints faxes. Nil when several do and none is available: the
    /// first to be ready takes the fax.
    static func target(available: [UUID], receivers: [UUID]) -> UUID? {
        available.first ?? (receivers.count == 1 ? receivers.first : nil)
    }

    /// Whether PRINT TO is offered: some printer PRINT alone would not mean.
    static func offersChoice(printers: Int, receivers: Int) -> Bool {
        printers > 1 || (printers == 1 && receivers == 0)
    }

    /// The next fax `printer` should print: the oldest waiting one that goes to it.
    static func next(for printer: UUID, faxes: [String], jobs: PrintJobs, available: [UUID]) -> String? {
        faxes.first { id in jobs[id].map { Self.printer(for: $0, available: available) == printer } ?? false }
    }

    /// Seconds until a fax that did not print is tried again, by tries so
    /// far: 5 s, 15 s, then every minute.
    static func retryDelay(tries: Int) -> Double {
        switch tries {
        case ...1: 5
        case 2: 15
        default: 60
        }
    }

    /// The line under a fax on the roll; nil with no job.
    static func line(_ job: PrintJob?, now: Date = Date(), calendar: Calendar = .current, locale: Locale = .current) -> String? {
        guard let job else { return nil }
        let name = (job.printerName ?? "PRINTER").uppercased()
        switch job.state {
        case .waiting:
            if job.held, job.chosen == true { return "NOT PRINTED ON \(name): \(job.reason ?? "PRINTER ERROR"). WILL RETRY" }
            if job.held { return "CUT SHORT ON \(name). WILL RETRY" }
            if let reason = job.reason { return "NOT PRINTED: \(reason). WILL RETRY" }
            return "WAITING FOR PRINTER"
        case .printing: return "PRINTING ON \(name)"
        case .printed: return "PRINTED ON \(name) \(time(job.at, now: now, calendar: calendar, locale: locale))"
        case .unconfirmed: return "SENT TO \(name) \(time(job.at, now: now, calendar: calendar, locale: locale)). NOT CONFIRMED"
        case .failed: return "NOT PRINTED: \(job.reason ?? "PRINTER ERROR")"
        }
    }

    static func time(_ date: Date?, now: Date, calendar: Calendar, locale: Locale) -> String {
        guard let date else { return "" }
        let f = DateFormatter()
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.locale = locale
        f.setLocalizedDateFormatFromTemplate("jmm")
        var text = f.string(from: date)
        if !calendar.isDate(date, inSameDayAs: now) {
            f.setLocalizedDateFormatFromTemplate("MMMd")
            text = f.string(from: date) + " " + text
        }
        return text.uppercased().replacingOccurrences(of: ",", with: "").replacingOccurrences(of: "\u{202F}", with: " ")
    }

    /// A failure, short, for the status line.
    static func reason(_ error: Error) -> String {
        switch error as? PrinterError {
        case .noBluetooth?: "BLUETOOTH OFF"
        case .notConnected?, .didNotConnect?, .notChosen?: "NOT CONNECTED"
        case .notReady?: "NO PAPER OR LID OPEN"
        case .unconfirmed?, .noAnswer?: "NO ANSWER"
        case .disconnected?: "DISCONNECTED"
        case .stalled?: "STOPPED TAKING DATA"
        case .badImage?: "FAX UNREADABLE"
        case .noPrinterAtAddress?, .notAnAddress?: "NOT ON NETWORK"
        case .localNetworkDenied?: "LOCAL NETWORK NOT ALLOWED"
        case .notReceiptPrinter?, .standardPrinter?: "NOT A RECEIPT PRINTER"
        default: "PRINTER ERROR"
        }
    }
}

extension FaxStore {
    var jobsURL: URL { root.appendingPathComponent("print-jobs.json") }
    var hasJobs: Bool { FileManager.default.fileExists(atPath: jobsURL.path) }

    func loadJobs() -> PrintJobs {
        guard let data = try? Data(contentsOf: jobsURL), let j = try? JSONDecoder().decode(PrintJobs.self, from: data) else { return PrintJobs() }
        return j
    }

    func saveJobs(_ jobs: PrintJobs) {
        try? JSONEncoder().encode(jobs).write(to: jobsURL, options: .atomic)
    }
}
