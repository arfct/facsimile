import Foundation

/// How a job is written to a printer over Low Energy, per printer and link.
/// docs/plans/2026-12-13-fast-multi-printer.md, section 1.
enum PrinterPacing: String, Equatable, Sendable {
    /// Write without response, as fast as iOS takes it
    /// (`canSendWriteWithoutResponse`), no pause of our own.
    case fast
    /// Write with response, a few in flight: the printer's module sets the pace.
    case acknowledged
    /// Write without response at the reference's rate (5,600 bytes/s), or
    /// the P1's 180 bytes 4 ms apart: the CTP500 and P1, as before.
    case paced

    var label: String {
        switch self {
        case .fast: "fast writes"
        case .acknowledged: "acknowledged writes"
        case .paced: "paced writes"
        }
    }

    /// The path for `profile` on a link whose write characteristic allows
    /// write without response (`withoutResponse`) and with response
    /// (`withResponse`); `escPosLink` for an ESC/POS-only service or ESC/POS
    /// over the ISSC UART. The CTP500 and P1 keep their paths: their notes
    /// (receipt-printers.md, phomemo-netum.md) found buffers that overflow.
    static func choose(profile: CatProtocol.Profile, withoutResponse: Bool, withResponse: Bool, escPosLink: Bool) -> PrinterPacing {
        // Bytes went missing on the NT-861 (2026-12-24), and a write without response reports no loss.
        if profile == .nt861, withResponse { return .acknowledged }
        if profile.escPosOnly { return withoutResponse ? .fast : .acknowledged }
        if profile == .p1 { return .paced }
        if escPosLink, withResponse { return .acknowledged }
        return .paced
    }
}

/// One line per job, for the printer log: bytes, rows, encoding, path, send
/// time and rate (KB of 1,000 bytes).
func jobLine(name: String, bytes: Int, rows: Int, encoding: String, path: String, seconds: Double) -> String {
    let rate = seconds > 0 ? Double(bytes) / seconds / 1000 : 0
    return "Job \(name): \(bytes) bytes, \(rows) rows, \(encoding), \(path), "
        + String(format: "%.2f s, %.1f KB/s", seconds, rate)
}

/// The last XON (`11`) or XOFF (`13`) in a notification: true to pause,
/// false to resume, nil when neither is there.
func xonXoff(_ bytes: [UInt8]) -> Bool? {
    for b in bytes.reversed() {
        if b == 0x13 { return true }
        if b == 0x11 { return false }
    }
    return nil
}
