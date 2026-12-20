//  Ported from CTP500-Print-Server (https://github.com/jamesccupps/CTP500-Print-Server),
//  ctp500/catproto.py. Its licence:
//
//  MIT License
//
//  Copyright (c) 2026 James Cupps
//
//  Permission is hereby granted, free of charge, to any person obtaining a copy
//  of this software and associated documentation files (the "Software"), to deal
//  in the Software without restriction, including without limitation the rights
//  to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
//  copies of the Software, and to permit persons to whom the Software is
//  furnished to do so, subject to the following conditions:
//
//  The above copyright notice and this permission notice shall be included in all
//  copies or substantial portions of the Software.
//
//  THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
//  IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
//  FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
//  AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
//  LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
//  OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
//  SOFTWARE.

import Foundation

/// The "cat printer" dialect, which most CTP500 units speak. Every command is
/// a framed packet:
///
///     51 78 <cmd> 00 <len lo> <len hi> <payload> <crc8 of payload> FF
///
///     A4 [30+n]      darkness level n = 1...5
///     AF [lo hi]     heating energy
///     BE [0|1]       image or text mode
///     BD [n]         motor speed, sent again every 200 rows
///     A1 [lo hi]     feed paper by n dots (the P1)
///     A2 [48 bytes]  one row of dots, LSB = leftmost, 1 = black
///     BF [runs]      one row run-length coded, (colour << 7) | count, used when shorter than A2
///     A3 [00]        device state; answered with 51 78 A3 01 ...
///     A8 [00]        device info
///     AE [10] / [00] printer to host: pause / resume sending
///
/// Byte for byte the same as `catproto.build_job` (the CTP500) and
/// `printer-fixtures.py p1_job` (the P1); the unit tests compare against
/// their output in tools/printer-fixtures.
enum CatProtocol {
    static let prefix: [UInt8] = [0x51, 0x78]
    static let deviceState: UInt8 = 0xA3
    static let deviceInfo: UInt8 = 0xA8
    static let feedPaper: UInt8 = 0xA1
    static let flow: UInt8 = 0xAE

    static let speed: UInt8 = 20
    static let rowFeedEvery = 200
    static let rowBytes = 48

    /// The reference's presets: (level 1...5, energy).
    enum Darkness: String, Sendable, CaseIterable {
        case light, normal, dark, darkest

        var setting: (level: UInt8, energy: UInt16) {
            switch self {
            case .light: (2, 10000)
            case .normal: (3, 14000)
            case .dark: (4, 19000)
            case .darkest: (5, 26000)
            }
        }
    }

    /// Which printer a job is for. Both speak the dialect; the job and the
    /// write pacing differ.
    enum Profile: String, Codable, Sendable, CaseIterable {
        /// The CTP500 and the reference's other printers.
        case ctp500
        /// The P1 (iPrint's `PrintModelUtils.p1`), advertising as `P1-…`.
        case p1
        /// Phomemo's M02 family: ESC/POS raster with Phomemo's header and
        /// footer, 384, 512 or 576 dots.
        case m02, m02s, m02pro
        /// The NETUM NT-861: generic ESC/POS, 576 dots, a cutter.
        case nt861
        /// The Epson TM-m30III: ESC/POS, 576 dots, a cutter, no buzzer.
        /// docs/plans/2026-12-18-epson-tm-m30iii.md.
        case tmm30iii
        /// Any other ESC/POS receipt printer found on the network: 80 mm,
        /// 576 dots, GS v 0, a cutter.
        case escpos80

        /// By advertised name: `P1-` is the P1; `M02S`, `M02 Pro`, other
        /// `M02` and `T02` the Phomemos; `TM-m30III_xxxxxx` (or
        /// `TM-m30III-H_xxxxxx`) the Epson TM-m30III; `NT-861`, `NT-H861`,
        /// `NETUM` or `TM-m30` (exactly `TM-m30III` is the NT-861's default
        /// name) the NT-861; anything else, the Epson's Low Energy name
        /// (`…-L`) included, the CTP500.
        init(name: String) {
            let n = name.uppercased()
            if let epson = Self.epsonBluetooth(n) {
                self = epson ? .tmm30iii : .ctp500
            } else if n.hasPrefix("P1-") {
                self = .p1
            } else if n.contains("M02S") {
                self = .m02s
            } else if n.contains("M02 PRO") || n.contains("M02PRO") || n.contains("M02_PRO") {
                self = .m02pro
            } else if n.contains("M02") || n.contains("T02") {
                self = .m02
            } else if ["NT-861", "NT-H861", "NT861", "NETUM", "TM-M30"].contains(where: n.contains) {
                self = .nt861
            } else {
                self = .ctp500
            }
        }

        /// A printer's name in the app, from the name it advertises: maker and
        /// model, matched as `init(name:)` matches. Nil for a name that says
        /// neither (a CTP500 or P1 advertises no maker), which shows as it is.
        /// Bluetooth names from docs/plans/2026-12-13-phomemo-netum.md; NETUM's
        /// from devices/netum-nt-861/profile.json.
        static func modelName(advertised name: String) -> String? {
            let n = name.uppercased()
            if let epson = Self.epsonBluetooth(n) { return epson ? "EPSON TM-M30III" : nil }
            if n.contains("M02S") { return "PHOMEMO M02S" }
            if n.contains("M02 PRO") || n.contains("M02PRO") || n.contains("M02_PRO") { return "PHOMEMO M02 PRO" }
            if n.contains("M02X") { return "PHOMEMO M02X" }
            if n.contains("M02") { return "PHOMEMO M02" }
            if n.contains("T02") { return "PHOMEMO T02" }
            if ["NT-861", "NT-H861", "NT861", "NETUM", "TM-M30"].contains(where: n.contains) { return "NETUM NT-861" }
            return nil
        }

        /// An Epson TM-m30III's Bluetooth name, upper-cased: `TM-M30III_` or
        /// `TM-M30III-H_` and its serial. True for its Classic name, false for
        /// its Low Energy name (ending `-L`, which needs Epson's SDK), nil for
        /// any other name (exactly `TM-M30III` is the NT-861).
        static func epsonBluetooth(_ n: String) -> Bool? {
            guard let prefix = ["TM-M30III_", "TM-M30III-H_"].first(where: n.hasPrefix),
                  n.count > prefix.count else { return nil }
            return !n.hasSuffix("-L")
        }

        /// The model, as shown on the Printer page.
        var label: String {
            switch self {
            case .ctp500: "CTP500"
            case .p1: "P1"
            case .m02: "M02"
            case .m02s: "M02S"
            case .m02pro: "M02 PRO"
            case .nt861: "NT-861"
            case .tmm30iii: "TM-M30III"
            case .escpos80: "ESC/POS 80MM"
            }
        }

        /// Prints the fax upside down by default, so its bottom comes out
        /// first: the Phomemo M02 family, the NT-861 and the TM-m30III (the
        /// NT-861's body). docs/plans/2026-12-13-fast-multi-printer.md.
        var rotatesByDefault: Bool {
            switch self {
            case .m02, .m02s, .m02pro, .nt861, .tmm30iii: true
            case .ctp500, .p1, .escpos80: false
            }
        }

        /// A receipt printer with a cutter: MORE SETTINGS offers CUT.
        var isReceipt: Bool { self == .nt861 || self == .tmm30iii || self == .escpos80 }

        /// A receipt printer that takes `ESC B`: MORE SETTINGS offers BEEP.
        /// Not the TM-m30III: it has no buzzer, and `ESC B` is not Epson's.
        var beeps: Bool { isReceipt && self != .tmm30iii }

        /// Dots a row.
        var dots: Int {
            switch self {
            case .ctp500, .p1, .m02: 384
            case .m02s: 512
            case .m02pro, .nt861, .tmm30iii, .escpos80: 576
            }
        }

        /// Takes GS ( L stored raster (the Epson TM-m30III command set): the
        /// NT-861 and the TM-m30III. MORE SETTINGS offers STORE THEN PRINT.
        var storesBands: Bool { self == .nt861 || self == .tmm30iii }

        /// STORE THEN PRINT starts on: the NT-861 (GS ( L bands) and the
        /// TM-m30III (whole GS 8 L blocks, `RasterJobs.epsonStoredRows`,
        /// measured 2026-12-20). docs/plans/2026-12-18-epson-tm-m30iii.md.
        var storesBandsByDefault: Bool { self == .nt861 || self == .tmm30iii }

        /// Maker and model, as the app shows a printer saved with this
        /// profile from a network probe (its `GS I` answer), not from a
        /// Bluetooth name. Nil for the cat-dialect models, which advertise no
        /// maker. Same as Android's `PrinterProfile.makerModel`.
        var makerModel: String? {
            switch self {
            case .ctp500, .p1: nil
            case .m02: "PHOMEMO M02"
            case .m02s: "PHOMEMO M02S"
            case .m02pro: "PHOMEMO M02 PRO"
            case .nt861: "NETUM NT-861"
            case .tmm30iii: "EPSON TM-M30III"
            case .escpos80: "ESC/POS PRINTER"
            }
        }

        /// Signals a full buffer with XOFF and XON, as a serial receipt
        /// printer. Not the Phomemos: their replies are binary.
        var xonXoff: Bool { self == .nt861 }

        /// Speaks only ESC/POS: never asked in the cat dialect.
        var escPosOnly: Bool {
            switch self {
            case .ctp500, .p1: false
            case .m02, .m02s, .m02pro, .nt861, .tmm30iii, .escpos80: true
            }
        }
    }

    /// The P1's settings, from iPrint: energy 5000, speed 10, no darkness
    /// packet, and paper fed with A1 rather than blank rows.
    static let p1Energy: UInt16 = 5000
    static let p1Speed: UInt8 = 10

    struct Packet: Equatable, Sendable {
        var cmd: UInt8
        var payload: [UInt8]
    }

    /// CRC-8, polynomial 0x07, initial value 0.
    static func crc8<C: Collection>(_ data: C) -> UInt8 where C.Element == UInt8 {
        var crc: UInt8 = 0
        for b in data {
            crc ^= b
            for _ in 0..<8 {
                crc = crc & 0x80 != 0 ? (crc << 1) ^ 0x07 : crc << 1
            }
        }
        return crc
    }

    static func packet(_ cmd: UInt8, _ payload: [UInt8]) -> [UInt8] {
        var out = [UInt8]()
        append(cmd, payload, to: &out)
        return out
    }

    static func append(_ cmd: UInt8, _ payload: [UInt8], to out: inout [UInt8]) {
        let n = payload.count
        out += prefix
        out += [cmd, 0, UInt8(n & 0xFF), UInt8(n >> 8)]
        out += payload
        out += [crc8(payload), 0xFF]
    }

    /// Every well-formed packet in a byte stream; garbage is skipped.
    static func parsePackets(_ data: [UInt8]) -> [Packet] {
        parse(data).packets
    }

    /// The packets, and how many bytes were used up: a caller buffering a
    /// stream keeps the bytes from `consumed` on, which may hold the start of
    /// a packet whose end has not come yet.
    static func parse(_ data: [UInt8]) -> (packets: [Packet], consumed: Int) {
        var out: [Packet] = []
        var i = 0
        while true {
            guard let at = find(prefix: data, from: i) else {
                // Keep a trailing 0x51 that may begin the next packet.
                let keep = data.last == prefix[0] ? 1 : 0
                return (out, data.count - keep)
            }
            i = at
            if i + 6 > data.count { return (out, i) }
            let n = Int(data[i + 4]) | Int(data[i + 5]) << 8
            let end = i + 6 + n + 2
            if end > data.count { return (out, i) }
            let payload = Array(data[(i + 6)..<(i + 6 + n)])
            if data[end - 1] == 0xFF, data[end - 2] == crc8(payload) {
                out.append(Packet(cmd: data[i + 2], payload: payload))
                i = end
            } else {
                i += 1
            }
        }
    }

    private static func find(prefix data: [UInt8], from start: Int) -> Int? {
        var i = start
        while i + 1 < data.count {
            if data[i] == prefix[0], data[i + 1] == prefix[1] { return i }
            i += 1
        }
        return nil
    }

    /// Run-length codes one packed row (MSB first, 1 = black); nil when the
    /// raw row is no longer.
    static func rle(_ row: ArraySlice<UInt8>) -> [UInt8]? {
        var runs = [UInt8]()
        var colour: UInt8? = nil
        var count = 0
        let limit = rowBytes
        for byte in row {
            for bit in stride(from: 7, through: 0, by: -1) {
                let px = (byte >> UInt8(bit)) & 1
                if px == colour {
                    count += 1
                    continue
                }
                if let c = colour {
                    while count > 127 {
                        runs.append(c << 7 | 127)
                        count -= 127
                    }
                    runs.append(c << 7 | UInt8(count))
                    if runs.count > limit { return nil }
                }
                colour = px
                count = 1
            }
        }
        guard let c = colour else { return [] }
        while count > 127 {
            runs.append(c << 7 | 127)
            count -= 127
        }
        runs.append(c << 7 | UInt8(count))
        return runs.count <= limit ? runs : nil
    }

    /// Each byte's bits reversed: the printer wants the leftmost dot in bit 0.
    static let lsb: [UInt8] = (0..<256).map { i in
        var v = UInt8(i), r: UInt8 = 0
        for _ in 0..<8 {
            r = r << 1 | (v & 1)
            v >>= 1
        }
        return r
    }

    enum EncodeError: Error, Equatable {
        case wrongLength(expected: Int, got: Int)
    }

    /// A complete job from packed rows (MSB = leftmost dot, 1 = black).
    ///
    /// `feedDots` blank rows follow the print to push it past the tear bar.
    /// Blank rows rather than the A1 feed command, which some firmware ignores.
    static func buildJob(rows: [UInt8], height: Int, darkness: Darkness = .normal,
                         feedDots: Int = 96, textMode: Bool = false) throws -> [UInt8] {
        guard rows.count == rowBytes * height else {
            throw EncodeError.wrongLength(expected: rowBytes * height, got: rows.count)
        }
        let feed = max(0, feedDots)
        let all = rows + [UInt8](repeating: 0, count: rowBytes * feed)
        let total = height + feed
        let (level, energy) = darkness.setting
        var out = [UInt8]()
        out.reserveCapacity(total * 24 + 64)
        append(0xA4, [0x30 + level], to: &out)
        append(0xAF, [UInt8(energy & 0xFF), UInt8(energy >> 8)], to: &out)
        append(0xBE, [textMode ? 1 : 0], to: &out)
        append(0xBD, [speed], to: &out)
        for y in 0..<total {
            let row = all[(y * rowBytes)..<((y + 1) * rowBytes)]
            if let coded = rle(row) {
                append(0xBF, coded, to: &out)
            } else {
                append(0xA2, row.map { lsb[Int($0)] }, to: &out)
            }
            if (y + 1) % rowFeedEvery == 0 {
                append(0xBD, [speed], to: &out)
            }
        }
        append(0xBD, [0x00], to: &out)
        append(deviceState, [0x00], to: &out)
        return out
    }

    /// A complete P1 job from packed rows (MSB = leftmost dot, 1 = black):
    ///
    ///     A8 00, AF 5000, BE 00, BD 0A, the rows, A1 feedDots, A8 00, A3 00
    ///
    /// A row is BF only when its run-length coding is under 48 bytes, else
    /// A2; no BD repeats. The closing A3 is answered when the printer gets
    /// there.
    static func buildP1Job(rows: [UInt8], height: Int, feedDots: Int = 96) throws -> [UInt8] {
        guard rows.count == rowBytes * height else {
            throw EncodeError.wrongLength(expected: rowBytes * height, got: rows.count)
        }
        let feed = UInt16(clamping: max(0, feedDots))
        var out = [UInt8]()
        out.reserveCapacity(height * 24 + 64)
        append(deviceInfo, [0x00], to: &out)
        append(0xAF, [UInt8(p1Energy & 0xFF), UInt8(p1Energy >> 8)], to: &out)
        append(0xBE, [0x00], to: &out)
        append(0xBD, [p1Speed], to: &out)
        for y in 0..<height {
            let row = rows[(y * rowBytes)..<((y + 1) * rowBytes)]
            if let coded = rle(row), coded.count < rowBytes {
                append(0xBF, coded, to: &out)
            } else {
                append(0xA2, row.map { lsb[Int($0)] }, to: &out)
            }
        }
        append(feedPaper, [UInt8(feed & 0xFF), UInt8(feed >> 8)], to: &out)
        append(deviceInfo, [0x00], to: &out)
        append(deviceState, [0x00], to: &out)
        return out
    }

    static func stateRequest() -> [UInt8] { packet(deviceState, [0x00]) }
    static func infoRequest() -> [UInt8] { packet(deviceInfo, [0x00]) }

    /// A3 reply, first byte: 01 out of paper (an open lid reads the same on
    /// the reference's printer), 02 lid open, 04 overheated, 08 low battery.
    struct State: Equatable, Sendable {
        var flags: UInt8
        /// Out of paper or lid open: nothing will come out.
        var blocking: Bool { flags & 0x03 != 0 }
    }

    /// The last state reply in `data`, if any.
    static func state(in packets: [Packet]) -> State? {
        packets.last { $0.cmd == deviceState && !$0.payload.isEmpty }.map { State(flags: $0.payload[0]) }
    }

    /// True when the printer asked to pause, false to resume, nil when there
    /// is no flow packet.
    static func flowSignal(_ packets: [Packet]) -> Bool? {
        var signal: Bool? = nil
        for p in packets where p.cmd == flow && !p.payload.isEmpty {
            signal = p.payload[0] != 0
        }
        return signal
    }
}
