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
    /// The width the renderer gives a photo on a 384-dot machine: the whole
    /// sheet, edge to edge. The recipient's machine may be wider; most are
    /// 384.
    static let previewDots = 384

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
                          levels: style.levels, contrast: style.contrast)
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
    /// default, apply in this order: levels, contrast; both change a copy of
    /// `lum`.
    @_optimize(speed)
    static func dither(_ lum: [Double], width w: Int, height h: Int, method: Method,
                       levels autoLevels: Bool = false, contrast: Bool = false) -> [UInt8] {
        precondition(lum.count == w * h, "luminance is not width × height")
        var lum = lum
        if autoLevels { levels(&lum) }
        if contrast { crush(&lum) }
        return method1(lum, w, h, method)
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

    /// Threshold, for line art and text: black below mid-grey, no dithering.
    static func cut(_ lum: [Double], _ w: Int, _ h: Int) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: w * h)
        for i in 0..<(w * h) where lum[i] < 128 { out[i] = 1 }
        return out
    }

    private static func method1(_ lum: [Double], _ w: Int, _ h: Int, _ method: Method) -> [UInt8] {
        switch method {
        case .dbs: return dbs(lum, w, h)
        case .floydSteinberg: return diffuse(lum, w, h, floyd, 16)
        case .bayer: return threshold(lum, w, h, bayer, 8)
        case .halftone: return threshold(lum, w, h, halftone, 8)
        case .threshold: return cut(lum, w, h)
        case .atkinson: return diffuse(lum, w, h, atkinsonKernel, 8)
        case .vonB: return vonB(lum, w, h)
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

// MARK: Von B

/// Direct binary search for a thermal head, as `dither.js`'s `vonB`: the
/// squared error between the dots and the photo as Näsänen's eye sees them at
/// 203 dpi and 30 cm, scored on square dots (0.8) and on dots that darken each
/// white edge-neighbour by 0.05 (0.2), against a sharpened target with a soft
/// knee near white and black. Floyd–Steinberg seeds it; toggles and swaps,
/// `vbAnneal` passes against a falling, hashed bar, then greedy until nothing
/// pays. The tables use sqrt and division only, both exact in IEEE
/// arithmetic, and the eye is rounded to six decimals.
extension Dither {
    static let vbA = 1.288497
    static let vbEye = 5
    static let vbR = 2 * vbEye
    static let vbSide = 2 * vbR + 1
    static let vbGain = 0.05
    static let vbW1 = 0.8
    static let vbW2 = 0.2
    static let vbSharpen = 0.5
    static let vbBlur: [Double] = [0.569844, 0.2054, 0.009619, 0.000059]
    static let vbFloor = 0.005
    static let vbKnee = 0.005
    static let vbConserve = 0.06
    static let vbAnneal = 6
    static let vbTemp = 0.07
    static let vbPasses = 40
    static let vbB = 16
    static let vbKR = vbR + 1
    static let vbKS = 2 * vbKR + 1
    /// Edge neighbours, (dy, dx): right, left, down, up.
    static let vbNB: [(Int, Int)] = [(0, 1), (0, -1), (1, 0), (-1, 0)]

    static let vbEyeH: [Double] = {
        let n = vbEye
        let s = 2 * n + 1
        var h = [Double](repeating: 0, count: s * s)
        for dy in -n...n {
            for dx in -n...n {
                let r2 = dy * dy + dx * dx
                let r = Double(r2).squareRoot()
                let taper = min(1, max(0, Double(n + 1) - r))
                let d = vbA * vbA + Double(r2)
                h[(dy + n) * s + dx + n] = taper / (d * d.squareRoot())
            }
        }
        let top = h[n * s + n]
        // Math.round: halves round up, as floor(x + 0.5).
        for i in 0..<(s * s) { h[i] = ((h[i] / top) * 1e6 + 0.5).rounded(.down) / 1e6 }
        return h
    }()

    static let vbC0: Double = {
        var s = 0.0
        for v in vbEyeH { s += v * v }
        return s
    }()

    static let vbC: [Double] = {
        let n = vbEye
        let s = 2 * n + 1
        let h = vbEyeH
        var c = [Double](repeating: 0, count: vbSide * vbSide)
        for oy in -vbR...vbR {
            for ox in -vbR...vbR {
                var acc = 0.0
                for y in -n...n {
                    let y2 = y + oy
                    if y2 < -n || y2 > n { continue }
                    for x in -n...n {
                        let x2 = x + ox
                        if x2 < -n || x2 > n { continue }
                        acc += h[(y + n) * s + x + n] * h[(y2 + n) * s + x2 + n]
                    }
                }
                c[(oy + vbR) * vbSide + ox + vbR] = acc
            }
        }
        for i in 0..<c.count { c[i] = c[i] / vbC0 }
        return c
    }()

    static func vbCAt(_ dy: Int, _ dx: Int) -> Double {
        dy < -vbR || dy > vbR || dx < -vbR || dx > vbR ? 0 : vbC[(dy + vbR) * vbSide + dx + vbR]
    }

    /// `vbC` on `vbK`'s grid, zero at the rim.
    static let vbCK: [Double] = {
        var k = [Double](repeating: 0, count: vbKS * vbKS)
        for dy in -vbR...vbR {
            for dx in -vbR...vbR { k[(dy + vbKR) * vbKS + dx + vbKR] = vbC[(dy + vbR) * vbSide + dx + vbR] }
        }
        return k
    }()

    /// A toggle's footprint on the gain printer by its edge neighbours, m =
    /// white × 5 + black: `vbK` holds the 80 footprints convolved with `vbC`,
    /// one after another; `vbFCF[m]` is each one's own energy.
    static let vbKF: (k: [Double], fcf: [Double]) = {
        let size = vbKS * vbKS
        var all = [Double](repeating: 0, count: 80 * size)
        var fcf = [Double](repeating: 0, count: 80)
        for m in 0..<80 {
            let white = m / 5
            let black = m % 5
            var pts: [(Int, Int, Double)] = [(0, 0, 1 - vbGain * Double(black))]
            for k in 0..<4 where white & (1 << k) != 0 { pts.append((vbNB[k].0, vbNB[k].1, vbGain)) }
            for dy in -vbKR...vbKR {
                for dx in -vbKR...vbKR {
                    var acc = 0.0
                    for (py, px, f) in pts { acc += f * vbCAt(dy - py, dx - px) }
                    all[m * size + (dy + vbKR) * vbKS + dx + vbKR] = acc
                }
            }
            var e = 0.0
            for (py, px, f) in pts { e += f * all[m * size + (py + vbKR) * vbKS + px + vbKR] }
            fcf[m] = e
        }
        return (all, fcf)
    }()

    /// Box mean over (2r + 1)² with edges repeated: rows, then columns.
    static func vbBox(_ a: [Double], _ w: Int, _ h: Int, _ r: Int) -> [Double] {
        var tmp = [Double](repeating: 0, count: w * h)
        var out = [Double](repeating: 0, count: w * h)
        let k = 1 / Double(2 * r + 1)
        for y in 0..<h {
            for x in 0..<w {
                var s = 0.0
                for d in -r...r { s += a[y * w + min(w - 1, max(0, x + d))] }
                tmp[y * w + x] = s * k
            }
        }
        for y in 0..<h {
            for x in 0..<w {
                var s = 0.0
                for d in -r...r { s += tmp[min(h - 1, max(0, y + d)) * w + x] }
                out[y * w + x] = s * k
            }
        }
        return out
    }

    /// Whether the photo holds anything near an extreme, 0...1; `a` is the
    /// distance from it.
    static func vbPresent(_ a: [Double], _ w: Int, _ h: Int) -> [Double] {
        let n = w * h
        var hi = [Double](repeating: 0, count: n)
        var lo = [Double](repeating: 0, count: n)
        for y in 0..<h {
            for x in 0..<w {
                var mx = -1.0
                var mn = 2.0
                for d in -2...2 {
                    let v = a[y * w + min(w - 1, max(0, x + d))]
                    if v > mx { mx = v }
                    if v < mn { mn = v }
                }
                hi[y * w + x] = mx
                lo[y * w + x] = mn
            }
        }
        var wt = [Double](repeating: 0, count: n)
        for y in 0..<h {
            for x in 0..<w {
                var mx = -1.0
                var mn = 2.0
                for d in -2...2 {
                    let j = min(h - 1, max(0, y + d)) * w + x
                    if hi[j] > mx { mx = hi[j] }
                    if lo[j] < mn { mn = lo[j] }
                }
                let i = y * w + x
                if a[i] < 0.25 && mx - mn < 0.2 { wt[i] = 1 }
            }
        }
        let b = vbBox(a, w, h, 1)
        var wb = [Double](repeating: 0, count: n)
        var wbb = [Double](repeating: 0, count: n)
        for i in 0..<n {
            wb[i] = wt[i] * b[i]
            wbb[i] = wt[i] * b[i] * b[i]
        }
        let gw = vbBox(wt, w, h, 7)
        let m1 = vbBox(wb, w, h, 7)
        let m2 = vbBox(wbb, w, h, 7)
        var out = [Double](repeating: 0, count: n)
        for i in 0..<n {
            if gw[i] <= 0.02 { continue }
            let mu = m1[i] / gw[i]
            let v = max(0, m2[i] / gw[i] - mu * mu)
            let q = min(1, max(0, (mu + 2 * v.squareRoot() - 0.003) / 0.007))
            out[i] = q * q * (3 - 2 * q)
        }
        return out
    }

    /// softplus as a parabola between -1 and 1: no exp().
    static func vbSoft(_ x: Double) -> Double {
        if x <= -1 { return 0 }
        if x >= 1 { return x }
        return ((x + 1) * (x + 1)) / 4
    }

    /// The target darkness 0...1: an unsharp mask, then the knee.
    static func vbTarget(_ lum: [Double], _ w: Int, _ h: Int) -> [Double] {
        let n = w * h
        var t0 = [Double](repeating: 0, count: n)
        for i in 0..<n { t0[i] = 1 - lum[i] / 255 }
        let r = vbBlur.count - 1
        var tmp = [Double](repeating: 0, count: n)
        for y in 0..<h {
            for x in 0..<w {
                var s = vbBlur[0] * t0[y * w + x]
                for d in 1...r { s += vbBlur[d] * (t0[y * w + max(0, x - d)] + t0[y * w + min(w - 1, x + d)]) }
                tmp[y * w + x] = s
            }
        }
        var s = [Double](repeating: 0, count: n)
        for y in 0..<h {
            for x in 0..<w {
                var b = vbBlur[0] * tmp[y * w + x]
                for d in 1...r { b += vbBlur[d] * (tmp[max(0, y - d) * w + x] + tmp[min(h - 1, y + d) * w + x]) }
                let i = y * w + x
                s[i] = t0[i] + vbSharpen * (t0[i] - b)
            }
        }
        let light = vbPresent(t0, w, h)
        var inv = [Double](repeating: 0, count: n)
        for i in 0..<n { inv[i] = 1 - t0[i] }
        let dark = vbPresent(inv, w, h)
        let lo = vbFloor
        let hi = 1 - vbFloor
        let b = vbKnee
        var t = [Double](repeating: 0, count: n)
        for i in 0..<n {
            let m = s[i] < 0.5 ? light[i] : dark[i]
            let c = min(1, max(0, s[i]))
            var y = lo + b * vbSoft((s[i] - lo) / b)
            y = hi - b * vbSoft((hi - y) / b)
            t[i] = (1 - m) * c + m * y
        }
        return t
    }

    /// An integer hash of (x, y, pass) to 0...255, its top byte, wrapping as
    /// Math.imul.
    static func vbHash(_ x: Int, _ y: Int, _ pass: Int) -> Int {
        var v = Int32(truncatingIfNeeded: x) &* 374761393
            &+ Int32(truncatingIfNeeded: y) &* 668265263
            &+ Int32(truncatingIfNeeded: pass + 1) &* -2048144777
        v = (v ^ Int32(bitPattern: UInt32(bitPattern: v) >> 13)) &* 1274126177
        v ^= Int32(bitPattern: UInt32(bitPattern: v) >> 16)
        return Int(UInt32(bitPattern: v) >> 24)
    }

    @_optimize(speed)
    static func vonB(_ lum: [Double], _ w: Int, _ h: Int) -> [UInt8] {
        let n = w * h
        let t = vbTarget(lum, w, h)
        var seed = [Double](repeating: 0, count: n)
        for i in 0..<n { seed[i] = 255 - 255 * t[i] }
        var outArray = diffuse(seed, w, h, floyd, 16)
        // Near the ends only swaps.
        var keep = [Bool](repeating: false, count: n)
        for i in 0..<n where t[i] > 0 && t[i] < 1 && (t[i] < vbConserve || t[i] > 1 - vbConserve) { keep[i] = true }
        // Each printer's error filtered by vbC: f1 square dots, f2 gain.
        var e1 = [Double](repeating: 0, count: n)
        var e2 = [Double](repeating: 0, count: n)
        for y in 0..<h {
            for x in 0..<w {
                let i = y * w + x
                e1[i] = Double(outArray[i]) - t[i]
                var k = 0
                if outArray[i] == 0 {
                    if x + 1 < w && outArray[i + 1] != 0 { k += 1 }
                    if x > 0 && outArray[i - 1] != 0 { k += 1 }
                    if y + 1 < h && outArray[i + w] != 0 { k += 1 }
                    if y > 0 && outArray[i - w] != 0 { k += 1 }
                }
                e2[i] = e1[i] + vbGain * Double(k)
            }
        }
        let E = vbEye
        let es = 2 * E + 1
        let H = vbEyeH
        let pw = w + 2 * E
        let ph = h + 2 * E
        var m1 = [Double](repeating: 0, count: pw * ph)
        var m2 = [Double](repeating: 0, count: pw * ph)
        for y in 0..<ph {
            let ky0 = y - 2 * E < 0 ? 2 * E - y : 0
            let ky1 = y >= h ? h - 1 - y + 2 * E : 2 * E
            for x in 0..<pw {
                let kx0 = x - 2 * E < 0 ? 2 * E - x : 0
                let kx1 = x >= w ? w - 1 - x + 2 * E : 2 * E
                var a1 = 0.0
                var a2 = 0.0
                var ky = ky0
                while ky <= ky1 {
                    let row = (y - 2 * E + ky) * w + x - 2 * E
                    let hrow = ky * es
                    var kx = kx0
                    while kx <= kx1 {
                        let c = H[hrow + kx]
                        a1 += c * e1[row + kx]
                        a2 += c * e2[row + kx]
                        kx += 1
                    }
                    ky += 1
                }
                m1[y * pw + x] = a1
                m2[y * pw + x] = a2
            }
        }
        var f1Array = [Double](repeating: 0, count: n)
        var f2Array = [Double](repeating: 0, count: n)
        for y in 0..<h {
            for x in 0..<w {
                var a1 = 0.0
                var a2 = 0.0
                for ky in 0..<es {
                    let row = (y + ky) * pw + x
                    let hrow = ky * es
                    for kx in 0..<es {
                        let c = H[hrow + kx]
                        a1 += c * m1[row + kx]
                        a2 += c * m2[row + kx]
                    }
                }
                f1Array[y * w + x] = a1 / vbC0
                f2Array[y * w + x] = a2 / vbC0
            }
        }
        let size = vbKS * vbKS
        let KR = vbKR
        let KS = vbKS
        let B = vbB
        let bw = (w + B - 1) / B
        let bh = (h + B - 1) / B
        var dirtyA = [Bool](repeating: true, count: bw * bh)
        var nextA = [Bool](repeating: false, count: bw * bh)
        let reach = (KR + 2 + B - 1) / B
        // Raw pointers and while loops: a Debug build does not optimise, and
        // ranges and buffer subscripts there cost a call each.
        let kAll = vbKF.k
        let fcf = vbKF.fcf
        let cAll = vbC
        let ck = vbCK
        kAll.withUnsafeBufferPointer { kBuf in
        ck.withUnsafeBufferPointer { ckBuf in
        cAll.withUnsafeBufferPointer { cBuf in
        f1Array.withUnsafeMutableBufferPointer { f1Buf in
        f2Array.withUnsafeMutableBufferPointer { f2Buf in
        outArray.withUnsafeMutableBufferPointer { outBuf in
            let K = kBuf.baseAddress!, CK = ckBuf.baseAddress!, C = cBuf.baseAddress!
            let f1 = f1Buf.baseAddress!, f2 = f2Buf.baseAddress!, out = outBuf.baseAddress!
            // The footprint index of pixel i at (y, x): white × 5 + black.
            func mask(_ i: Int, _ y: Int, _ x: Int) -> Int {
                var white = 0
                var black = 0
                if x + 1 < w { if out[i + 1] != 0 { black += 1 } else { white |= 1 } }
                if x > 0 { if out[i - 1] != 0 { black += 1 } else { white |= 2 } }
                if y + 1 < h { if out[i + w] != 0 { black += 1 } else { white |= 4 } }
                if y > 0 { if out[i - w] != 0 { black += 1 } else { white |= 8 } }
                return white * 5 + black
            }
            // f2 at (qy, qx), plus a × footprint kp centred on (py, px).
            func f2at(_ qy: Int, _ qx: Int, _ a: Double, _ py: Int, _ px: Int, _ kp: Int) -> Double {
                f2[qy * w + qx] + a * K[kp + (qy - py + KR) * KS + qx - px + KR]
            }
            // A footprint's sum over f2, f2 moved by a × kp at (py, px).
            func dot2(_ y: Int, _ x: Int, _ m: Int, _ a: Double, _ py: Int, _ px: Int, _ kp: Int) -> Double {
                let white = m / 5
                let black = m - 5 * white
                var s = (1 - vbGain * Double(black)) * f2at(y, x, a, py, px, kp)
                if white & 1 != 0 { s += vbGain * f2at(y, x + 1, a, py, px, kp) }
                if white & 2 != 0 { s += vbGain * f2at(y, x - 1, a, py, px, kp) }
                if white & 4 != 0 { s += vbGain * f2at(y + 1, x, a, py, px, kp) }
                if white & 8 != 0 { s += vbGain * f2at(y - 1, x, a, py, px, kp) }
                return s
            }
            func stamp(_ y: Int, _ x: Int, _ a: Double, _ m: Int) {
                let k = m * size
                var qy = max(0, y - KR)
                let y1 = min(h - 1, y + KR)
                let x0 = max(0, x - KR)
                let x1 = min(w - 1, x + KR)
                while qy <= y1 {
                    let krow = (qy - y + KR) * KS - x + KR
                    let row = qy * w
                    var qx = x0
                    while qx <= x1 {
                        f2[row + qx] += a * K[k + krow + qx]
                        f1[row + qx] += a * CK[krow + qx]
                        qx += 1
                    }
                    qy += 1
                }
            }
            func touch(_ y: Int, _ x: Int) {
                let by = y / B
                let bx = x / B
                for j in (by - reach)...(by + reach) where j >= 0 && j < bh {
                    for k in (bx - reach)...(bx + reach) where k >= 0 && k < bw { nextA[j * bw + k] = true }
                }
            }
            var pass = 0
            while pass < vbAnneal + vbPasses {
                let temp = pass < vbAnneal ? vbTemp * (1 - Double(pass) / Double(vbAnneal)) : 0
                var changed = 0
                for by in 0..<bh {
                    for bx in 0..<bw where dirtyA[by * bw + bx] {
                        let yEnd = min(h, by * B + B)
                        let xEnd = min(w, bx * B + B)
                        var y = by * B
                        while y < yEnd {
                            var x = bx * B
                            while x < xEnd {
                                let i = y * w + x
                                let a: Double = out[i] != 0 ? -1 : 1
                                let mp = mask(i, y, x)
                                let kp = mp * size
                                let dp = vbW1 * (2 * a * f1[i] + 1) + vbW2 * (2 * a * dot2(y, x, mp, 0, y, x, 0) + fcf[mp])
                                var best = keep[i] ? Double.infinity : dp
                                var sy = 0
                                var sx = 0
                                var swap = false
                                out[i] ^= 1
                                var dy = -1
                                while dy <= 1 {
                                    let ry = y + dy
                                    if ry >= 0 && ry < h {
                                        var dx = -1
                                        while dx <= 1 {
                                            let rx = x + dx
                                            // out[i] is flipped, so a dot of the other colour now matches it.
                                            if !(dy == 0 && dx == 0) && rx >= 0 && rx < w && out[ry * w + rx] == out[i] {
                                                let j = ry * w + rx
                                                let mr = mask(j, ry, rx)
                                                let f1r = f1[j] + a * C[(dy + vbR) * vbSide + dx + vbR]
                                                let d = dp + vbW1 * (-2 * a * f1r + 1)
                                                    + vbW2 * (-2 * a * dot2(ry, rx, mr, a, y, x, kp) + fcf[mr])
                                                if d < best {
                                                    best = d
                                                    sy = dy
                                                    sx = dx
                                                    swap = true
                                                }
                                            }
                                            dx += 1
                                        }
                                    }
                                    dy += 1
                                }
                                out[i] ^= 1
                                let bar = temp > 0 ? temp * ((Double(vbHash(x, y, pass)) + 0.5) / 128) : -1e-9
                                if best < bar {
                                    changed += 1
                                    out[i] ^= 1
                                    stamp(y, x, a, mp)
                                    touch(y, x)
                                    if swap {
                                        let ry = y + sy
                                        let rx = x + sx
                                        let j = ry * w + rx
                                        let mr = mask(j, ry, rx)
                                        out[j] ^= 1
                                        stamp(ry, rx, -a, mr)
                                    }
                                }
                                x += 1
                            }
                            y += 1
                        }
                    }
                }
                if changed == 0 && pass >= vbAnneal { break }
                if pass + 1 < vbAnneal {
                    for b in 0..<dirtyA.count { dirtyA[b] = true }
                    for b in 0..<nextA.count { nextA[b] = false }
                } else {
                    Swift.swap(&dirtyA, &nextA)
                    for b in 0..<nextA.count { nextA[b] = false }
                }
                pass += 1
            }
        }
        }
        }
        }
        }
        }
        return outArray
    }
}
