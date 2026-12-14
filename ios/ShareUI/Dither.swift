import UIKit

/// A photo as the fax prints it, so the FAX sheet can show it in black and
/// white before it is sent: a line-for-line port of
/// `server/public/render/dither.js` (photo-dithering plan). Given the same
/// luminance it must give the same dots as the renderer, so every step is
/// plain `Double` arithmetic in `dither.js`'s order (no fused multiply-adds,
/// which Swift never forms on its own), levels use an integer histogram, the
/// halftone screen is ranked by integer keys, and the eye filter in DBS is
/// rounded to six decimals. `FacsimileTests/DitherTests.swift` checks it
/// against `tools/dither-fixtures/dither.json`. `Dither.Method` and
/// `PhotoStyle` are in `Shared/PhotoStyle.swift`, since the payload names them.
///
/// The photo itself is scaled by UIKit, not the renderer's canvas, so the
/// preview and the print can differ by a dot here and there.
extension Dither {
    /// The width the renderer gives a photo on a 384-dot machine: the sheet
    /// less its 8-dot padding on each side. The recipient's machine may be
    /// wider; most are 384.
    static let previewDots = 368

    /// A photo's luminance, 0 to 255 per pixel, row by row.
    struct Luminance: Sendable {
        var lum: [Double]
        var width: Int
        var height: Int
    }

    /// `image` drawn `width` pixels wide on white, then dithered.
    static func image(_ image: UIImage, style: PhotoStyle, width: Int = previewDots) -> UIImage? {
        guard let l = luminance(image, width: width) else { return nil }
        return self.image(l, style: style)
    }

    /// Dithered luminance as an image, one pixel a dot.
    static func image(_ l: Luminance, style: PhotoStyle) -> UIImage? {
        let dots = dither(l.lum, width: l.width, height: l.height, method: style.method,
                          levels: style.levels, contrast: style.contrast, standard: style.standard)
        return image(dots: dots, width: l.width, height: l.height)
    }

    /// `image` drawn `width` pixels wide on white, as luminance.
    static func luminance(_ image: UIImage, width: Int = previewDots) -> Luminance? {
        guard let cg = image.cgImage ?? image.preparingForDisplay()?.cgImage else { return nil }
        let size = image.size
        guard size.width > 0, size.height > 0, width > 0 else { return nil }
        let height = max(1, Int((size.height * CGFloat(width) / size.width).rounded()))
        var rgba = [UInt8](repeating: 255, count: width * height * 4)
        let drawn = rgba.withUnsafeMutableBytes { buffer -> Bool in
            guard let ctx = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
            ctx.interpolationQuality = .high
            // Draw through UIKit so the photo's orientation is honoured.
            UIGraphicsPushContext(ctx)
            ctx.translateBy(x: 0, y: CGFloat(height))
            ctx.scaleBy(x: 1, y: -1)
            UIImage(cgImage: cg, scale: 1, orientation: image.imageOrientation)
                .draw(in: CGRect(x: 0, y: 0, width: width, height: height))
            UIGraphicsPopContext()
            return true
        }
        guard drawn else { return nil }
        return Luminance(lum: luminance(rgba: rgba, count: width * height), width: width, height: height)
    }

    /// RGBA pixels to luminance, as `render.js` weighs them.
    static func luminance(rgba: [UInt8], count n: Int) -> [Double] {
        var lum = [Double](repeating: 255, count: n)
        for i in 0..<n {
            let r = Double(rgba[i * 4]), g = Double(rgba[i * 4 + 1]), b = Double(rgba[i * 4 + 2])
            lum[i] = 0.2126 * r + 0.7152 * g + 0.0722 * b
        }
        return lum
    }

    /// Dots, one byte each, 1 for black, as a grey image of black and white.
    static func image(dots: [UInt8], width: Int, height: Int) -> UIImage? {
        let pixels = dots.map { $0 == 1 ? UInt8(0) : UInt8(255) }
        let data = Data(pixels) as CFData
        guard let provider = CGDataProvider(data: data),
              let out = CGImage(
                width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8,
                bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        else { return nil }
        return UIImage(cgImage: out, scale: 1, orientation: .up)
    }

    // MARK: dither.js

    /// `lum`: luminance 0...255 per pixel, row by row. One byte per pixel, 1
    /// for a black dot. `dither.js`'s `dither`. The options, all off by
    /// default, apply in this order: levels, contrast, standard; levels and
    /// contrast change a copy of `lum`.
    @_optimize(speed)
    static func dither(_ lum: [Double], width w: Int, height h: Int, method: Method,
                       levels autoLevels: Bool = false, contrast: Bool = false, standard: Bool = false) -> [UInt8] {
        precondition(lum.count == w * h, "luminance is not width × height")
        var lum = lum
        if autoLevels { levels(&lum) }
        if contrast { crush(&lum) }
        if !standard { return method1(lum, w, h, method) }
        let hh = (h + 1) / 2
        let half = method1(halveRows(lum, w, h), w, hh, method)
        var out = [UInt8](repeating: 0, count: w * h)
        for y in 0..<h {
            let from = (y >> 1) * w
            out.replaceSubrange(y * w..<(y + 1) * w, with: half[from..<from + w])
        }
        return out
    }

    /// High contrast: the cheap scanner of a 1990s fax. An S-curve sends
    /// everything below 64 to black and above 192 to white; only the
    /// midtones between are left to dither. In place.
    @_optimize(speed)
    static func crush(_ lum: inout [Double]) {
        for i in 0..<lum.count {
            let t = min(1, max(0, (lum[i] - 64) / 128))
            lum[i] = 255 * t * t * (3 - 2 * t)
        }
    }

    /// Standard mode: Group 3's 98 lines per inch, half the 196 of fine mode
    /// and of a 203 dpi head. Each pair of rows is averaged, to be dithered
    /// as one and printed twice. An odd last row stands alone.
    @_optimize(speed)
    static func halveRows(_ lum: [Double], _ w: Int, _ h: Int) -> [Double] {
        let hh = (h + 1) / 2
        var out = [Double](repeating: 0, count: w * hh)
        for y in 0..<hh {
            let a = 2 * y * w
            let b = 2 * y + 1 < h ? a + w : a
            for x in 0..<w { out[y * w + x] = (lum[a + x] + lum[b + x]) / 2 }
        }
        return out
    }

    private static func method1(_ lum: [Double], _ w: Int, _ h: Int, _ method: Method) -> [UInt8] {
        switch method {
        case .dbs: return dbs(lum, w, h)
        case .floydSteinberg: return diffuse(lum, w, h, floyd, 16)
        case .bayer: return threshold(lum, w, h, bayer, 8)
        case .halftone: return threshold(lum, w, h, halftone, 8)
        case .atkinson: return diffuse(lum, w, h, atkinsonKernel, 8)
        }
    }

    /// Stretches luminance so the darkest 1% is black and the lightest 1%
    /// white. In place; returns whether it changed anything.
    @discardableResult @_optimize(speed)
    static func levels(_ lum: inout [Double]) -> Bool {
        let n = lum.count
        if n == 0 { return false }
        var hist = [Int](repeating: 0, count: 256)
        for i in 0..<n { hist[Int(min(255, max(0, lum[i].rounded(.down))))] += 1 }
        var lo = 0
        var hi = 255
        var cum = 0
        for b in 0..<256 {
            cum += hist[b]
            if cum * 100 > n {
                lo = b
                break
            }
        }
        cum = 0
        for b in 0..<256 {
            cum += hist[b]
            if cum * 100 >= n * 99 {
                hi = b + 1
                break
            }
        }
        if hi - lo < 2 { return false }
        let k = 255 / Double(hi - lo)
        let low = Double(lo)
        for i in 0..<n { lum[i] = min(255, max(0, (lum[i] - low) * k)) }
        return true
    }

    /// Error diffusion. kernel: (dx, dy, weight), weights over div.
    @_optimize(speed)
    static func diffuse(_ lum: [Double], _ w: Int, _ h: Int, _ kernel: [(Int, Int, Double)], _ div: Double) -> [UInt8] {
        var l = lum
        var out = [UInt8](repeating: 0, count: w * h)
        l.withUnsafeMutableBufferPointer { l in
            out.withUnsafeMutableBufferPointer { out in
                for y in 0..<h {
                    for x in 0..<w {
                        let i = y * w + x
                        let old = l[i]
                        let v: Double = old < 128 ? 0 : 255
                        if v == 0 { out[i] = 1 }
                        let err = (old - v) / div
                        for (dx, dy, k) in kernel {
                            let nx = x + dx
                            let ny = y + dy
                            if nx >= 0, nx < w, ny < h { l[ny * w + nx] += err * k }
                        }
                    }
                }
            }
        }
        return out
    }

    static let atkinsonKernel: [(Int, Int, Double)] = [(1, 0, 1), (2, 0, 1), (-1, 1, 1), (0, 1, 1), (1, 1, 1), (0, 2, 1)]
    static let floyd: [(Int, Int, Double)] = [(1, 0, 7), (-1, 1, 3), (0, 1, 5), (1, 1, 1)]

    /// A threshold matrix of ranks 0..n²-1: a pixel is black when its
    /// luminance is below (rank + 0.5) / n² × 255.
    @_optimize(speed)
    static func threshold(_ lum: [Double], _ w: Int, _ h: Int, _ ranks: [Int], _ n: Int) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: w * h)
        let cells = Double(n * n)
        for y in 0..<h {
            for x in 0..<w {
                let t = ((Double(ranks[(y % n) * n + (x % n)]) + 0.5) / cells) * 255
                if lum[y * w + x] < t { out[y * w + x] = 1 }
            }
        }
        return out
    }

    /// Bayer's 8×8 ordered matrix.
    static let bayer: [Int] = {
        var m = [0]
        var n = 1
        while n < 8 {
            var next = [Int](repeating: 0, count: 4 * n * n)
            for y in 0..<n {
                for x in 0..<n {
                    let v = 4 * m[y * n + x]
                    next[y * 2 * n + x] = v
                    next[y * 2 * n + x + n] = v + 2
                    next[(y + n) * 2 * n + x] = v + 3
                    next[(y + n) * 2 * n + x + n] = v + 1
                }
            }
            m = next
            n *= 2
        }
        return m
    }()

    /// A clustered-dot screen at 45°: in the rotated coordinates u = x - y and
    /// v = x + y each 8×8 tile holds two dots, which grow from their centres
    /// as the image darkens. On a 203 dpi head the dots are 5.7 dots apart,
    /// about 36 lines per inch.
    static let halftone: [Int] = {
        var keys: [(Int, Int)] = []
        for y in 0..<8 {
            for x in 0..<8 {
                let du = (((x - y) % 8) + 8) % 8 - 4
                let dv = (x + y) % 8 - 4
                keys.append((du * du + dv * dv, y * 8 + x))
            }
        }
        keys.sort { $0.0 != $1.0 ? $0.0 < $1.0 : $0.1 < $1.1 }
        var ranks = [Int](repeating: 0, count: 64)
        // Centres first: the nearest pixel turns black at the lightest grey.
        for (pos, key) in keys.enumerated() { ranks[key.1] = 63 - pos }
        return ranks
    }()

    // Direct binary search (Analoui and Allebach 1992): starting from
    // Floyd–Steinberg, toggle a dot or swap it with a neighbour wherever that
    // brings the dots, as the eye blurs them, closer to the photo; repeat
    // until a pass changes nothing, at most `passes` times. The eye is a
    // Gaussian of sigma 1.2 dots; `cpp` is its autocorrelation.
    static let sigma = 1.2
    static let radius = 6
    static let passes = 8
    static let side = 2 * radius + 1
    static let cpp: [Double] = {
        let r = radius
        var c = [Double](repeating: 0, count: side * side)
        for dy in -r...r {
            for dx in -r...r {
                let e = exp(-Double(dy * dy + dx * dx) / (4 * sigma * sigma))
                // Math.round: halves round up, as floor(x + 0.5).
                c[(dy + r) * side + dx + r] = (e * 1e6 + 0.5).rounded(.down) / 1e6
            }
        }
        return c
    }()

    @_optimize(speed)
    static func dbs(_ lum: [Double], _ w: Int, _ h: Int) -> [UInt8] {
        var out = diffuse(lum, w, h, floyd, 16)
        let n = w * h
        let R = radius
        let side = side
        var e = [Double](repeating: 0, count: n)
        for i in 0..<n { e[i] = Double(out[i]) - (1 - lum[i] / 255) }
        var err = [Double](repeating: 0, count: n)
        // Raw pointers and while loops: a Debug build does not optimise, and
        // ranges and buffer subscripts there cost a call each. The loops
        // visit what dither.js's do, in its order, skipping only the
        // out-of-bounds cells it skips with `continue`.
        cpp.withUnsafeBufferPointer { cppBuffer in
            err.withUnsafeMutableBufferPointer { errBuffer in
                out.withUnsafeMutableBufferPointer { outBuffer in
                    let cpp = cppBuffer.baseAddress!, err = errBuffer.baseAddress!, out = outBuffer.baseAddress!
                    /// err += a × cpp, centred on (py, px).
                    func spread(_ py: Int, _ px: Int, _ a: Double) {
                        var ky = max(-R, -py)
                        let kyEnd = min(R, h - 1 - py)
                        let kxStart = max(-R, -px)
                        let kxEnd = min(R, w - 1 - px)
                        while ky <= kyEnd {
                            let row = (py + ky) * w + px
                            let krow = (ky + R) * side + R
                            var kx = kxStart
                            while kx <= kxEnd {
                                err[row + kx] += a * cpp[krow + kx]
                                kx += 1
                            }
                            ky += 1
                        }
                    }
                    // err = e convolved with cpp.
                    for y in 0..<h {
                        for x in 0..<w {
                            let v = e[y * w + x]
                            if v == 0 { continue }
                            spread(y, x, v)
                        }
                    }
                    let c0 = cpp[R * side + R]
                    func add(_ py: Int, _ px: Int, _ a: Double) {
                        out[py * w + px] ^= 1
                        spread(py, px, a)
                    }
                    var pass = 0
                    while pass < passes {
                        var changed = 0
                        var y = 0
                        while y < h {
                            var x = 0
                            while x < w {
                                let i = y * w + x
                                // a0: the change in darkness if this dot flips.
                                let a0: Double = out[i] != 0 ? -1 : 1
                                var best = c0 + 2 * a0 * err[i]
                                var by = 0
                                var bx = 0
                                var swap = false
                                if best >= 0 { best = 0 }
                                var dy = -1
                                while dy <= 1 {
                                    var dx = -1
                                    while dx <= 1 {
                                        let ny = y + dy
                                        let nx = x + dx
                                        if !(dy == 0 && dx == 0), ny >= 0, ny < h, nx >= 0, nx < w {
                                            let j = ny * w + nx
                                            if out[j] != out[i] {
                                                let d = 2 * c0 - 2 * cpp[(dy + R) * side + dx + R] + 2 * a0 * (err[i] - err[j])
                                                if d < best {
                                                    best = d
                                                    by = dy
                                                    bx = dx
                                                    swap = true
                                                }
                                            }
                                        }
                                        dx += 1
                                    }
                                    dy += 1
                                }
                                if best < 0 {
                                    changed += 1
                                    add(y, x, a0)
                                    if swap { add(y + by, x + bx, -a0) }
                                }
                                x += 1
                            }
                            y += 1
                        }
                        if changed == 0 { break }
                        pass += 1
                    }
                }
            }
        }
        return out
    }
}
