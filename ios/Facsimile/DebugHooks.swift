#if DEBUG
import SwiftUI
import UIKit
import WidgetKit

/// Environment hooks so a debug build can be driven without taps. Pass them
/// with `SIMCTL_CHILD_<NAME>=… xcrun simctl launch …`. See ios/README.md.
///
///     FACSIMILE_RESET=1            forget the machine and every saved fax
///     FACSIMILE_SERVER=url         the server to register with
///     FACSIMILE_RENDER_MANIFEST=url  the renderer manifest to check instead of the server's
///     FACSIMILE_MACHINE_NAME=…     with _NUMBER: ask for a code and claim
///     FACSIMILE_MACHINE_NUMBER=…   with FACSIMILE_CODE, without the sheet
///     FACSIMILE_CODE=digits        the code to claim with; on the simulator
///                                  it is 000000 when unset, the
///                                  VERIFY_DEV_CODE of server/.dev.vars.example
///     FACSIMILE_SETUP_NAME=…       with _NUMBER: fill in the setup sheet,
///     FACSIMILE_SETUP_NUMBER=…     press VERIFY, type FACSIMILE_CODE and
///                                  press CLAIM, through the sheet itself
///     FACSIMILE_SETUP_PAUSE=s      seconds between those steps (default 3)
///     FACSIMILE_SKIP_SETUP=1       do not open setup when there is no machine
///     FACSIMILE_FAKE_MACHINE=NAME  save a made-up claimed machine (no server;
///                                  polls fail), for screenshots of the sheets
///     FACSIMILE_FAKE_NUMBERS=1     give the machine an account of three made-up
///                                  addresses, an email the default (no server)
///     FACSIMILE_LINK=url           open this link as if tapped (a person's
///                                  /to/ link or a reader's /r/<code>)
///     FACSIMILE_FIXTURES=1         put the bundled fixture faxes on the roll
///     FACSIMILE_FORM=stamp         open the FAX sheet on that form (ShareUI/ComposeView.swift)
///     FACSIMILE_RE, FACSIMILE_MESSAGE   fill the FAX sheet's RE and MESSAGE
///     FACSIMILE_TO, FACSIMILE_TO_NAME   open the FAX sheet to that number and name
///     FACSIMILE_FORM_SWIPE=0.5     hold the form pages mid-swipe (ShareUI/CoverPreview.swift)
///     FACSIMILE_CHECKS=urgent,reply    tick those check boxes on the FAX sheet
///     FACSIMILE_COMPOSE_FOCUS=message|re  start typing in that field, keyboard up
///     FACSIMILE_COMPOSE_SCROLL=bottom  scroll the page shown to its end
///     FACSIMILE_RENDER_SAMPLES=1   render the renderer page's own samples
///                                  as if they had arrived, no server needed
///     FACSIMILE_PRINT_FIXTURE=1    print a fixture a few seconds after launch
///     FACSIMILE_SEND_TEST=number   send a test fax as the share extension does
///     FACSIMILE_UNPRINTED=1        give the faxes on the roll made-up print jobs, one in each state
///     FACSIMILE_SENT_FIXTURES=1    keep three made-up sent faxes, as Sender keeps
///                                  them, with each status (no server)
///     FACSIMILE_ROLL=sent          open the roll on SENT
///     FACSIMILE_SEND_AGAIN=id      open the FAX sheet on that sent fax, as SEND AGAIN does
///                                  (with FACSIMILE_SENT_FIXTURES=1: sent-fixture-1 to -3)
///     FACSIMILE_FORWARD=id|last    open the FAX sheet on that received fax, as FORWARD does
///     FACSIMILE_COVER=1            and press ADD COVER, there or on SEND AGAIN's
///     FACSIMILE_NET_PRINTER=host:port  add a network NT-861 at that address, the
///                                  default and first (127.0.0.1:port is the Mac)
///     FACSIMILE_NET_TEST=1         then print a test sheet on it
///     FACSIMILE_NET_ADD=host:port  add what answers there as ADDRESS's ADD does
///                                  (then FACSIMILE_NET_TEST=1 prints on it)
///     FACSIMILE_NET_FOUND=host:port  ADD MACHINE's network search, of that host only
///     FACSIMILE_SERVER_PRINTER=1   keep a made-up printer by server (ADD BY SERVER),
///                                  ID ep_EXAMPLEexample0123456789, no server;
///                                  =connected marks it seen
///     FACSIMILE_DEFAULT=screen|name  make ON SCREEN or that printer the default machine
///                                  (with FACSIMILE_FAKE_PRINTERS=1: the M02 Pro, 576 dots)
///     FACSIMILE_HD=1               turn HD PREVIEWS on (0: off)
///     FACSIMILE_FOUND=P1-85F9,+GB03,AirPods  ADD MACHINE's NEARBY list, made up
///                                  (`+`: advertises a printer service)
///     FACSIMILE_SHOW=setup|machine|add-machine|add-by-server|server-printer|reader|number|add-number|compose|picker|widgets|widgets-short   open that screen (setup: FAX NUMBER;
///                                  machine (or printer): the first printer's page; reader: the e-reader's; picker: the FAX sheet on TO;
///                                  number: the page of the account's second address; add-number: ADD NUMBER;
///                                  widgets-short: the widget with a short cut of the latest fax)
///     FACSIMILE_SETUP_SCROLL=end       with FACSIMILE_SHOW=setup: the sheet opens scrolled to its end (READ RECEIPTS)
///     FACSIMILE_COMPOSE_PHOTOS=n       the FAX sheet opens with n sample photos attached (at most 4)
///     FACSIMILE_COMPOSE_PHOTO_FILE=path  and with this image file first (a path on the Mac works
///                                  in the simulator)
///     FACSIMILE_COMPOSE_DITHER=method  each attached photo's method (atkinson, halftone, …)
///     FACSIMILE_COMPOSE_LEVELS=1       and AUTO LEVELS on
///     FACSIMILE_COMPOSE_CONTRAST=1     and HIGH CONTRAST on
///     FACSIMILE_COMPOSE_PREVIEW=1      the first photo's black and white preview opens
///     FACSIMILE_COMPOSE_CROP=1         the first photo's crop screen opens
///     FACSIMILE_CROP_RATIO=1:1         each attached photo cropped to that ratio (original, 1:1, 4:3, …)
///     FACSIMILE_CROP_ZOOM=2            and zoomed in that far (1 to 3)
///     FACSIMILE_CROP_CENTER=0.4,0.5    and centred there, in fractions of the photo
@MainActor
enum DebugHooks {
    static var env: [String: String] { ProcessInfo.processInfo.environment }

    /// FACSIMILE_CODE, or 000000 on the simulator when it is unset.
    static var code: String? {
        if let c = env["FACSIMILE_CODE"] { return c }
        #if targetEnvironment(simulator)
        return "000000"
        #else
        return nil
        #endif
    }

    /// FACSIMILE_SETUP_NAME and _NUMBER: the setup sheet fills itself in and
    /// presses its own buttons.
    static func setupDrive(machine: Machine) -> SetupView.Drive? {
        guard let name = env["FACSIMILE_SETUP_NAME"], let number = env["FACSIMILE_SETUP_NUMBER"],
              let code else { return nil }
        let server = env["FACSIMILE_SERVER"] ?? machine.config?.server ?? MachineConfig.defaultServer
        let pause = env["FACSIMILE_SETUP_PAUSE"].flatMap(Double.init) ?? 3
        return SetupView.Drive(name: name, number: number, server: server, code: code, pause: pause)
    }

    /// FACSIMILE_SHOW=machine (or printer): FAX NUMBER opens on the first
    /// printer's page (ON SCREEN's with none); add-machine: on ADD MACHINE;
    /// reader: on the e-reader's page; number: on the account's second
    /// address's; add-number: on ADD NUMBER.
    static func opensPage(machine: Machine) -> SetupView.Page? {
        switch ProcessInfo.processInfo.environment["FACSIMILE_SHOW"] {
        case "machine", "printer": .machine(machine.printer.printers.first?.id)
        case "add-machine": .addMachine
        case "add-by-server": .addByServer
        case "server-printer": machine.serverPrinters.list.first.map { .serverPrinter($0.id) }
        case "reader": .reader
        case "number": (machine.config?.numbers.dropFirst().first ?? machine.config?.numbers.first).map { .number($0.number) }
        case "add-number": .addNumber
        default: nil
        }
    }

    static func run(machine: Machine, showSetup: @escaping () -> Void, showCompose: @escaping () -> Void,
                    showPrinter: @escaping () -> Void, openLink: @escaping (URL) -> Void,
                    sendAgain: @escaping (SentFax) -> Void, forward: @escaping (SavedFax) -> Void) async {
        let env = env
        let store = machine.store
        if env["FACSIMILE_RESET"] == "1" {
            // As a release would: the push token goes before the machine's token.
            if let old = machine.config { await machine.forgetPush(old) }
            try? store.removeAllFaxes()
            try? store.removeAllSent()
            try? FileManager.default.removeItem(at: store.configURL)
            try? FileManager.default.removeItem(at: store.recentsURL)
            try? FileManager.default.removeItem(at: store.peopleURL)
            store.saveUnprinted([])
            store.saveQueues(PrintQueues())
            machine.config = nil
            machine.reload()
            WidgetCenter.shared.reloadAllTimelines()
            Log.debug.info("Reset machine and faxes")
        }
        if let name = env["FACSIMILE_MACHINE_NAME"], let number = env["FACSIMILE_MACHINE_NUMBER"] {
            let server = env["FACSIMILE_SERVER"] ?? machine.config?.server ?? MachineConfig.defaultServer
            do {
                guard let code = code else { throw ClaimFailure.other("set FACSIMILE_CODE") }
                let sent = try await machine.requestCode(number: number, server: server)
                try await machine.register(name: name, number: sent.number, server: server, code: sent.codeRequired ? code : nil)
                Log.debug.info("Registered from env: \(machine.config?.machineID ?? "-", privacy: .public)")
            } catch {
                Log.debug.error("Register from env failed: \(error.localizedDescription, privacy: .public)")
            }
        }
        if let name = env["FACSIMILE_FAKE_MACHINE"] {
            let fake = MachineConfig(server: env["FACSIMILE_SERVER"] ?? MachineConfig.defaultServer, name: name,
                                     number: "+15105550142", machineID: "fake-machine", token: "fake-token",
                                     handle: "4M8RZT2KQB")
            try? store.saveConfig(fake)
            machine.config = fake
            Log.debug.info("Saved a fake claimed machine")
        }
        if env["FACSIMILE_FAKE_NUMBERS"] == "1" {
            if machine.config != nil {
                machine.keep(fakeAccount)
                Log.debug.info("Gave the machine three made-up numbers")
            } else {
                Log.debug.error("FACSIMILE_FAKE_NUMBERS: no machine; set FACSIMILE_FAKE_MACHINE too")
            }
        }
        if env["FACSIMILE_FIXTURES"] == "1" {
            loadFixtures(into: machine)
        }
        if env["FACSIMILE_FAKE_PRINTERS"] == "1" {
            let m02 = UUID(uuidString: "6F1D0C2A-0000-4000-8000-000000000003")!
            machine.printer.debugReplace([
                PrinterChoice(id: m02, name: "M02 Pro", dialect: .escpos),
                PrinterChoice(id: UUID(uuidString: "6F1D0C2A-0000-4000-8000-000000000001")!, name: "TM-m30III", profile: .tmm30iii, dialect: .escpos),
                PrinterChoice(id: UUID(uuidString: "6F1D0C2A-0000-4000-8000-000000000002")!, name: "Stone Printer", dialect: .cat, enabled: false),
            ], default: m02)
            Log.debug.info("Added three made-up printers")
        }
        if let mode = env["FACSIMILE_SERVER_PRINTER"] {
            let fake = ServerPrinter(id: "debug-server-printer", name: ServerPrinterSetup.name, epsonID: "ep_EXAMPLEexample0123456789",
                                     server: "https://facsimile.fyi", added: Date())
            machine.serverPrinters.debugReplace([fake], seen: mode == "connected" ? [fake.id: "2026-12-20T12:00:00Z"] : [:])
            Log.debug.info("Kept a made-up printer by server")
        }
        if let hd = env["FACSIMILE_HD"] {
            machine.setHDPreviews(hd == "1")
            Log.debug.info("HD PREVIEWS \(machine.hdPreviews): \(store.previewDots) dots")
        }
        if let name = env["FACSIMILE_DEFAULT"] {
            // ON SCREEN for `screen`, else the printer of that name.
            if name == "screen" {
                machine.printer.setDefault(nil)
            } else if let p = machine.printer.printers.first(where: { $0.name == name || $0.displayName == name.uppercased() }) {
                machine.printer.setDefault(p.id)
            }
            Log.debug.info("Default machine \(name, privacy: .public)")
        }
        if let text = env["FACSIMILE_FOUND"] {
            machine.printer.debugFound(text.split(separator: ",").map(String.init))
            Log.debug.info("Made up the NEARBY list")
        }
        if let text = env["FACSIMILE_NET_PRINTER"] {
            if let a = NetPrinter.parseAddress(text) {
                let address = NetPrinter.formatAddress(host: a.host, port: a.port)
                let id = UUID(uuidString: "6F1D0C2A-0000-4000-8000-000000009100")!
                let rest = machine.printer.printers.filter { $0.id != id && $0.address != address }
                machine.printer.debugReplace([PrinterChoice(id: id, name: "NT-861", profile: .nt861, dialect: .escpos,
                                                            transport: .network, address: address)] + rest, default: id)
                machine.printer.checkNetwork(id)
                Log.debug.info("Took a network printer at \(address, privacy: .public)")
                if env["FACSIMILE_NET_TEST"] == "1" {
                    Task {
                        do {
                            guard let rows = TestSheet.rows(machine: machine.config, dots: CatProtocol.Profile.nt861.dots) else { throw PrinterError.badImage }
                            try await machine.printer.print(rows, on: id)
                            Log.debug.info("Net test sheet printed")
                        } catch {
                            Log.debug.error("Net test sheet failed: \(error.localizedDescription, privacy: .public)")
                        }
                    }
                }
            } else {
                Log.debug.error("FACSIMILE_NET_PRINTER: not an address")
            }
        }
        if let text = env["FACSIMILE_NET_ADD"] {
            do {
                let probe = try await machine.printer.probe(text)
                let id = machine.printer.addNetwork(probe)
                machine.printer.setDefault(id)
                Log.debug.info("Added \(probe.maker ?? "-", privacy: .public) \(probe.model ?? "-", privacy: .public) at \(probe.address, privacy: .public)")
                if env["FACSIMILE_NET_TEST"] == "1",
                   let rows = TestSheet.rows(machine: machine.config, dots: machine.printer.printer(id)?.printDots ?? PrintRows.dots) {
                    try await machine.printer.print(rows, on: id)
                    Log.debug.info("Net test sheet printed")
                }
            } catch {
                Log.debug.error("FACSIMILE_NET_ADD failed: \(error.localizedDescription, privacy: .public)")
            }
        }
        if let text = env["FACSIMILE_NET_FOUND"], let a = NetPrinter.parseAddress(text) {
            machine.printer.searchNetwork(only: [a.host], port: a.port)
        }
        if env["FACSIMILE_SENT_FIXTURES"] == "1" {
            loadSentFixtures(into: machine)
        }
        if env["FACSIMILE_UNPRINTED"] == "1" {
            // One print job in each state, newest fax first, for the roll's status lines.
            let p = machine.printer.printers.first
            let name = p?.displayName ?? "M02 Pro"
            let states: [PrintJob] = [
                PrintJob(state: .printed, printer: p?.id, printerName: name, at: Date(), tries: 1),
                PrintJob(state: .waiting, printer: p?.id, printerName: name, reason: "NO PAPER OR LID OPEN", tries: 1),
                PrintJob(state: .printing, printer: p?.id, printerName: name),
                PrintJob(),
                PrintJob(state: .waiting, printer: p?.id, printerName: name, held: true, reason: "DISCONNECTED", tries: 1),
                PrintJob(state: .unconfirmed, printer: p?.id, printerName: name, reason: "NO ANSWER", at: Date().addingTimeInterval(-86_400), tries: 1),
                PrintJob(state: .failed, reason: "FAX UNREADABLE", tries: 1),
            ]
            var jobs = PrintJobs()
            for (i, fax) in machine.faxes.reversed().enumerated() { jobs.jobs[fax.id] = states[i % states.count] }
            machine.debugSetJobs(jobs)
            Log.debug.info("Made up print jobs for \(machine.faxes.count) faxes")
        }
        if env["FACSIMILE_RENDER_SAMPLES"] == "1" {
            await renderSamples(machine: machine)
        }
        if env["FACSIMILE_PRINT_FIXTURE"] == "1" {
            Task {
                try? await Task.sleep(for: .seconds(2.5))
                printFixture(machine: machine)
            }
        }
        if let to = env["FACSIMILE_SEND_TEST"], let config = machine.config {
            await sendTest(to: to, config: config, store: store)
        }
        if let which = env["FACSIMILE_LIVE_ACTIVITY"] {
            startSampleActivities(which.split(separator: ",").map(String.init))
        }
        if let link = env["FACSIMILE_LINK"].flatMap(URL.init(string:)) {
            // Straight to the app's handler: an https link given to
            // UIApplication.open goes to Safari unless the simulator has
            // verified the Universal Link.
            openLink(link)
        }
        if let id = env["FACSIMILE_SEND_AGAIN"] {
            if let fax = machine.sent.first(where: { $0.id == id }) {
                sendAgain(fax)
            } else {
                Log.debug.error("FACSIMILE_SEND_AGAIN: no sent fax \(id, privacy: .public)")
            }
        }
        if let id = env["FACSIMILE_FORWARD"] {
            if let fax = id == "last" ? machine.faxes.last : machine.faxes.first(where: { $0.id == id }) {
                forward(fax)
            } else {
                Log.debug.error("FACSIMILE_FORWARD: no received fax \(id, privacy: .public)")
            }
        }
        switch env["FACSIMILE_SHOW"] {
        case "setup": showSetup()
        case "printer", "machine", "add-machine", "add-by-server", "server-printer", "reader", "number", "add-number": showPrinter()
        case "compose", "picker", "myself": showCompose()
        case "widgets": showWidgets()
        case "live-activities": showLiveActivities()
        case "widgets-short": showWidgets(short: true)
        default: break
        }
    }

    /// FACSIMILE_LIVE_ACTIVITY=send,print (or sent, printed, failed,
    /// send-failed): sample Live Activities for screenshots, with made-up
    /// names (live-activities plan).
    static func startSampleActivities(_ which: [String]) {
        let la = LiveActivities.shared
        Log.debug.info("Live Activities enabled: \(la.enabled, privacy: .public)")
        for w in which {
            switch w {
            case "send":
                la.start(.send, party: FaxActivity.to("Margot"), key: "debug-send", state: FaxActivity.dialing())
            case "sent":
                la.start(.send, party: FaxActivity.to("Margot"), key: "debug-sent", state: FaxActivity.sent(ref: "FX-000025"))
            case "send-failed":
                la.start(.send, party: FaxActivity.to("Margot"), key: "debug-send-failed",
                         state: FaxActivity.sendFailed("NO MACHINE ANSWERS TO ~7K3M9QXA2F."))
            case "print", "printed", "failed":
                var job = PrintJob()
                job.printerName = "Kitchen"
                job.state = w == "print" ? .printing : w == "printed" ? .printed : .failed
                job.reason = w == "failed" ? "NO PAPER OR LID OPEN" : nil
                job.tries = 1
                la.start(.print, party: FaxActivity.from(name: "MARGOT", number: nil), key: "debug-\(w)",
                         state: FaxActivity.state(for: job))
            default: break
            }
        }
    }

    /// FACSIMILE_FAKE_NUMBERS: an email address the default, two phone numbers.
    static let fakeAccount = Account(sendFrom: "margot@example.com", numbers: [
        LinkedNumber(number: "margot@example.com", handle: "7K3M9QXA2F", isDefault: true),
        LinkedNumber(number: "+15105550142", handle: "4M8RZT2KQB", isDefault: false),
        LinkedNumber(number: "+442071838750", handle: "Q4N8T2VB6R", isDefault: false),
    ])

    /// The FAX sheet's content: `FACSIMILE_COMPOSE_PHOTOS` sample photos,
    /// bars of black as in the sent fixtures, each a different count.
    static func composeContent() -> SharedContent {
        let n = min(SharedContent.maxPhotos, Int(env["FACSIMILE_COMPOSE_PHOTOS"] ?? "") ?? 0)
        let images = (0..<max(0, n)).map { k in
            UIGraphicsImageRenderer(size: CGSize(width: 900, height: 600)).image { ctx in
                UIColor.white.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 900, height: 600))
                UIColor.black.setFill()
                for i in 0..<(3 + k * 2) { ctx.fill(CGRect(x: 40 + i * 70, y: 60 + i * 30, width: 44, height: 480 - i * 30)) }
            }
        }
        var content = SharedContent(images: images)
        if let path = env["FACSIMILE_COMPOSE_PHOTO_FILE"] {
            if let image = UIImage(contentsOfFile: path) {
                content.photos.insert(.init(source: image), at: 0)
                content.photos = Array(content.photos.prefix(SharedContent.maxPhotos))
            } else {
                Log.debug.error("FACSIMILE_COMPOSE_PHOTO_FILE: no image at \(path, privacy: .public)")
            }
        }
        let method = env["FACSIMILE_COMPOSE_DITHER"].flatMap(Dither.Method.init(rawValue:)) ?? PhotoStyle().method
        let style = PhotoStyle(method: method, levels: env["FACSIMILE_COMPOSE_LEVELS"] == "1",
                               contrast: env["FACSIMILE_COMPOSE_CONTRAST"] == "1")
        for i in content.photos.indices { content.photos[i].style = style }
        // FACSIMILE_CROP_RATIO=1:1, FACSIMILE_CROP_ZOOM=2 and
        // FACSIMILE_CROP_CENTER=0.4,0.5 crop every attached photo.
        let ratio = env["FACSIMILE_CROP_RATIO"].flatMap(PhotoCrop.Ratio.init(rawValue:))
        let zoom = env["FACSIMILE_CROP_ZOOM"].flatMap(Double.init)
        let center = env["FACSIMILE_CROP_CENTER"].map { $0.split(separator: ",").compactMap { Double($0) } }
        if ratio != nil || zoom != nil || center != nil {
            for i in content.photos.indices {
                let c = center.flatMap { $0.count == 2 ? CGPoint(x: $0[0], y: $0[1]) : nil } ?? CGPoint(x: 0.5, y: 0.5)
                content.photos[i].setCrop(.make(ratio ?? .original, zoom: zoom ?? 1, center: c,
                                                source: content.photos[i].aspect))
            }
        }
        return content
    }

    static func fixtureURLs() -> [URL] {
        (1...8).compactMap { Bundle.main.url(forResource: "fixture-\($0)", withExtension: "png") }
    }

    static func loadFixtures(into machine: Machine) {
        let urls = fixtureURLs()
        let base = Date().addingTimeInterval(-3600)
        for (i, url) in urls.enumerated() {
            let id = "fixture-\(i + 1)"
            guard !machine.store.contains(id: id), let data = try? Data(contentsOf: url),
                  let image = UIImage(data: data), let cg = image.cgImage else { continue }
            _ = try? machine.store.saveFax(id: id, png: data, width: cg.width, height: cg.height,
                                           ref: "FX-00000\(i + 1)", from: Party(name: "MARGOT", number: nil, handle: "7K3M9QXA2F"),
                                           date: nil, receivedAt: base.addingTimeInterval(Double(i) * 60))
        }
        machine.reload()
        WidgetCenter.shared.reloadAllTimelines()
        Log.debug.info("Loaded \(urls.count) fixtures; roll has \(machine.faxes.count)")
    }

    /// Three sent faxes as `Sender` keeps them, one PRINTED, one to two
    /// recipients VIEWED and DELIVERED, with a photo, one to UNCLAIMED and
    /// WAITING; drawn when SENT shows.
    static func loadSentFixtures(into machine: Machine) {
        let store = machine.store
        let from = Party(name: machine.config?.name.uppercased() ?? "MARGOT",
                         number: SentStatus.mask(machine.config?.fromNumber ?? "+15105550142"),
                         handle: machine.config?.fromHandle)
        let photo = UIGraphicsImageRenderer(size: CGSize(width: 900, height: 500)).image { ctx in
            UIColor.white.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 900, height: 500))
            UIColor.black.setFill()
            for i in 0..<9 { ctx.fill(CGRect(x: 40 + i * 95, y: 40 + i * 40, width: 60, height: 420 - i * 40)) }
        }
        let jpeg = ImageScaler.jpeg(photo).map { [$0] } ?? []
        let now = Date()
        let fixtures: [(SentFax, String, [Data])] = [
            (SentFax(id: "sent-fixture-1", ref: "FX-000101", sentAt: now.addingTimeInterval(-7200), from: from, photos: 0,
                     recipients: [SentRecipient(to: "+14155550188", name: "Dan", status: .printed,
                                                viewedAt: now.addingTimeInterval(-7000), printedAt: now.addingTimeInterval(-6900))]),
             Payload.html(form: .form("standard"), re: "Lunch", message: "Noon at the usual place.\nBring the map.", photoCount: 0), []),
            (SentFax(id: "sent-fixture-2", ref: "FX-000102", sentAt: now.addingTimeInterval(-1800), from: from, photos: jpeg.count,
                     recipients: [SentRecipient(to: "~7K3M9QXA2F", name: "Margot", status: .viewed, viewedAt: now.addingTimeInterval(-1500)),
                                  SentRecipient(to: "+14155550123", name: "Theo", status: .ok)]),
             Payload.html(form: .form("stamp"), re: "Bars", message: "Nine bars of black.", photoCount: jpeg.count), jpeg),
            (SentFax(id: "sent-fixture-3", ref: "FX-000103", sentAt: now.addingTimeInterval(-60), from: from, photos: 0,
                     recipients: [SentRecipient(to: "+14155550199", name: nil, status: .unclaimed),
                                  SentRecipient(to: "~4QP7ZX2M9K", name: "June", status: .waiting)]),
             Payload.html(form: .none, re: nil, message: "Is this thing on?", photoCount: 0), []),
        ]
        for (fax, html, jpegs) in fixtures where !store.listSent().contains(where: { $0.id == fax.id }) {
            try? store.saveSent(fax, html: html, jpegs: jpegs)
        }
        machine.reload()
        Log.debug.info("Kept \(fixtures.count) sent fixtures; SENT has \(machine.sent.count)")
    }

    /// Renders each of `window.facsimileSamples` through the same path a
    /// received transmission takes, minus the server.
    static func renderSamples(machine: Machine) async {
        do {
            let json = try await FaxRenderer.shared.evaluate("return JSON.stringify(window.facsimileSamples || {});") as? String ?? "{}"
            let samples = (try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]) ?? [:]
            Log.debug.info("Renderer samples: \(samples.keys.sorted().joined(separator: ","), privacy: .public)")
            for name in samples.keys.sorted() {
                guard let sample = samples[name] as? [String: Any],
                      var transmission = sample["transmission"] as? [String: Any] else { continue }
                let id = "sample-\(name)"
                transmission["id"] = id
                let photos = sample["photos"] as? [String] ?? []
                do {
                    let result = try await FaxRenderer.shared.render(transmission: transmission, photos: photos)
                    machine.store.removeFax(id: id)
                    let saved = try machine.store.saveFax(id: id, png: result.png, width: result.bitmap.width,
                                                          height: result.bitmap.height, ref: transmission["ref"] as? String,
                                                          from: Party(name: name.uppercased(), number: nil), date: nil)
                    Log.debug.info("Rendered sample \(name, privacy: .public): \(saved.width)x\(saved.height)")
                } catch {
                    Log.debug.error("Sample \(name, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
                }
            }
            machine.reload()
            WidgetCenter.shared.reloadAllTimelines()
        } catch {
            Log.debug.error("Samples failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    static func printFixture(machine: Machine) {
        guard let url = fixtureURLs().first, let data = try? Data(contentsOf: url),
              let cg = UIImage(data: data)?.cgImage else { return }
        let id = "print-\(Int(Date().timeIntervalSince1970))"
        guard let saved = try? machine.store.saveFax(id: id, png: data, width: cg.width, height: cg.height,
                                                     ref: "FX-TEST", from: Party(name: "MARGOT", number: nil), date: nil)
        else { return }
        Log.debug.info("Printing fixture as \(id, privacy: .public)")
        machine.arrive(saved)
        WidgetCenter.shared.reloadAllTimelines()
    }

    static func sendTest(to raw: String, config: MachineConfig, store: FaxStore) async {
        let region = PhoneNumber.region(ofE164: config.number) ?? PhoneNumber.localeRegion
        guard let number = PhoneNumber.address(raw, region: region) else {
            Log.debug.error("SEND_TEST: \(raw, privacy: .public) is not a number")
            return
        }
        let image = UIGraphicsImageRenderer(size: CGSize(width: 900, height: 600)).image { ctx in
            UIColor.white.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 900, height: 600))
            UIColor.black.setFill()
            for i in 0..<9 { ctx.fill(CGRect(x: 40 + i * 95, y: 60 + i * 50, width: 60, height: 480 - i * 50)) }
        }
        do {
            let sent = try await Sender(config: config).send(
                to: [number], form: .form("standard"), re: "TEST <& \"QUOTES\">",
                message: "A test from the debug hook.\nSecond line.\n\nhttps://example.com/a?b=1&c=2",
                images: [image])
            store.rememberRecipient(Recipient(name: nil, number: number, label: nil))
            Log.debug.info("SEND_TEST sent ref \(sent.ref, privacy: .public), \(sent.transmissions) transmissions")
        } catch {
            Log.debug.error("SEND_TEST failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: Widget preview

    /// FACSIMILE_SHOW=live-activities: every Live Activity state as the Lock
    /// Screen draws it, in the app, for screenshots where the simulator
    /// cannot be locked.
    static func showLiveActivities() {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first,
              let root = scene.windows.first?.rootViewController else { return }
        let host = UIHostingController(rootView: LiveActivityPreview())
        host.modalPresentationStyle = .fullScreen
        root.present(host, animated: false)
    }

    static func showWidgets(short: Bool = false) {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first,
              let root = scene.windows.first?.rootViewController else { return }
        let host = UIHostingController(rootView: WidgetPreview(short: short))
        host.modalPresentationStyle = .fullScreen
        root.present(host, animated: false)
    }
}

/// The Live Activity's Lock Screen view in each state, on a dark ground
/// like the Lock Screen's, 364 pt wide as on a 402 pt phone.
struct LiveActivityPreview: View {
    var body: some View {
        let to = FaxActivity.to("Margot")
        let from = FaxActivity.from(name: "MARGOT", number: nil)
        let cards: [(FaxActivityAttributes, FaxActivity.State, Bool)] = [
            (.init(kind: .send, party: to, key: "1"), FaxActivity.dialing(), false),
            (.init(kind: .send, party: to, key: "2"), FaxActivity.sent(ref: "FX-000025"), false),
            (.init(kind: .send, party: to, key: "3"), FaxActivity.sendFailed("NO MACHINE ANSWERS TO ~7K3M9QXA2F."), false),
            (.init(kind: .print, party: from, key: "4"), job(.waiting), false),
            (.init(kind: .print, party: from, key: "5"), job(.printing), false),
            (.init(kind: .print, party: from, key: "6"), job(.printed), false),
            (.init(kind: .print, party: from, key: "7"), job(.failed, "NO PAPER OR LID OPEN"), false),
            (.init(kind: .print, party: from, key: "8"), job(.printing), true),
        ]
        return ScrollView {
            VStack(spacing: 12) {
                ForEach(cards, id: \.0.key) { card in
                    FaxActivityLockScreen(attributes: card.0, state: card.1, stale: card.2)
                        .frame(width: 364)
                        .background(Color.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 24))
                }
            }
            .padding(.vertical, 60)
            .frame(maxWidth: .infinity)
        }
        .background(LinearGradient(colors: [.indigo, .black], startPoint: .top, endPoint: .bottom))
    }

    private func job(_ s: PrintJob.State, _ reason: String? = nil) -> FaxActivity.State {
        var j = PrintJob()
        j.state = s
        j.printerName = "Kitchen"
        j.reason = reason
        j.tries = s == .waiting ? 0 : 1
        return FaxActivity.state(for: j)
    }
}

/// The widget's view at the iPhone's small, medium and large sizes, drawn in
/// the app so it can be screenshotted. Sizes are those of a 402 pt wide phone.
/// `short` draws only the top rows of the latest fax, a sheet that fits.
struct WidgetPreview: View {
    var short = false

    var body: some View {
        let store = FaxStore.shared
        let latest = store.latest().flatMap { UIImage(contentsOfFile: store.imageURL(for: $0).path) }
        let image = short ? latest.flatMap(Self.top) : latest
        ScrollView {
            VStack(spacing: 24) {
                HStack(spacing: 24) {
                    tile(FaxSheetView(image: image), width: 170, height: 170)
                    tile(FaxSheetView(image: nil), width: 170, height: 170)
                }
                tile(FaxSheetView(image: image), width: 364, height: 170)
                tile(FaxSheetView(image: image), width: 364, height: 382)
            }
            .padding(.vertical, 40)
            .frame(maxWidth: .infinity)
        }
        .background(LinearGradient(colors: [.orange, .purple, .blue], startPoint: .topLeading, endPoint: .bottomTrailing))
    }

    /// The top 160 rows of a sheet: short enough to fit the small and medium
    /// widgets whole.
    static func top(of image: UIImage) -> UIImage? {
        guard let cg = image.cgImage,
              let cut = cg.cropping(to: CGRect(x: 0, y: 0, width: cg.width, height: min(cg.height, 160))) else { return nil }
        return UIImage(cgImage: cut, scale: image.scale, orientation: .up)
    }

    private func tile(_ view: some View, width: CGFloat, height: CGFloat) -> some View {
        view
            .frame(width: width, height: height)
            // A stand-in for the glass tile, which only the Home Screen draws.
            .background(.ultraThinMaterial)
            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
    }
}
#endif
