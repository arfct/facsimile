//  Ported from CTP500-Print-Server (https://github.com/jamesccupps/CTP500-Print-Server),
//  ctp500/protocol.py. Its licence:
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

/// The CTP500's other dialect, a small ESC/POS subset, spoken over Bluetooth
/// Classic RFCOMM. iOS cannot reach RFCOMM without MFi, so the app never sends
/// this; it is here so both apps hold the same encoders, checked against the
/// same fixtures.
///
///     1B 40                       reset
///     1D 49 F0 nn                 darkness
///     1D 76 30 00 xL xH yL yH ..  raster, 48 bytes a row, MSB = leftmost dot
///     0A                          feed one line
enum EscPos {
    static let rowBytes = 48
    static let maxBlockLines = 256

    static let initialize: [UInt8] = [0x1B, 0x40]
    static let darknessPrefix: [UInt8] = [0x1D, 0x49, 0xF0]
    static let rasterPrefix: [UInt8] = [0x1D, 0x76, 0x30, 0x00]
    static let statusRequest: [UInt8] = [0x1E, 0x47, 0x03]
    static let lineFeed: UInt8 = 0x0A

    enum Darkness: UInt8, Sendable {
        case light = 8, normal = 15, dark = 25, darkest = 40
    }

    static func buildJob(rows: [UInt8], height: Int, darkness: Darkness = .normal, feed: Int = 4) throws -> [UInt8] {
        guard rows.count == rowBytes * height else {
            throw CatProtocol.EncodeError.wrongLength(expected: rowBytes * height, got: rows.count)
        }
        var out = initialize + darknessPrefix + [darkness.rawValue]
        var top = 0
        while top < height {
            let lines = min(maxBlockLines, height - top)
            out += rasterPrefix
            out += [UInt8(rowBytes & 0xFF), UInt8(rowBytes >> 8), UInt8(lines & 0xFF), UInt8(lines >> 8)]
            out += rows[(top * rowBytes)..<((top + lines) * rowBytes)]
            top += lines
        }
        out += [UInt8](repeating: lineFeed, count: max(0, feed))
        return out
    }
}
