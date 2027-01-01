import Foundation
import ImageIO
import Testing
import UIKit
@testable import Facsimile

/// Drawing and stickers (docs/plans/2026-12-30-draw-and-stickers.md): the
/// marks, their picture, and the payload it goes in.
@MainActor
@Suite(.serialized)
struct MarksTests {
    /// 2 by 2 pixels: black and white over white and clear.
    private let check: Sticker = {
        let ctx = CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 8, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 1, height: 2))
        ctx.fill(CGRect(x: 1, y: 1, width: 1, height: 1))
        ctx.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 1, width: 1, height: 1))
        return Sticker(id: "check", name: "CHECK", width: 0.25, image: ctx.makeImage()!)
    }()

    private func line(_ y: CGFloat, from: CGFloat = 0.2, to: CGFloat = 0.8) -> [CGPoint] {
        stride(from: from, through: to, by: 0.05).map { CGPoint(x: $0, y: y) }
    }

    private func store() throws -> FaxStore {
        let store = FaxStore(root: FileManager.default.temporaryDirectory.appendingPathComponent("marks-\(UUID().uuidString)", isDirectory: true))
        try store.saveConfig(MachineConfig(server: "http://127.0.0.1:1", name: "Margot", number: "+15105550142",
                                           machineID: "m", token: "t", handle: "4M8RZT2KQB"))
        return store
    }

    /// The picture as RGBA, read back through ImageIO.
    private func pixels(_ png: Data) throws -> (width: Int, height: Int, at: (Int, Int) -> [UInt8], all: Set<[UInt8]>) {
        let source = try #require(CGImageSourceCreateWithData(png as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let w = image.width, h = image.height
        var data = [UInt8](repeating: 0, count: w * h * 4)
        data.withUnsafeMutableBytes {
            let ctx = CGContext(data: $0.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            ctx?.interpolationQuality = .none
            ctx?.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        var all: Set<[UInt8]> = []
        for i in stride(from: 0, to: data.count, by: 4) { all.insert(Array(data[i..<i + 4])) }
        let copy = data
        return (w, h, { x, y in Array(copy[(y * w + x) * 4..<(y * w + x) * 4 + 4]) }, all)
    }

    private let black: [UInt8] = [0, 0, 0, 255], white: [UInt8] = [255, 255, 255, 255], clear: [UInt8] = [0, 0, 0, 0]

    // MARK: The marks

    @Test func drawsErasesAndUndoes() {
        var marks = Marks()
        #expect(marks.isEmpty && !marks.canUndo && marks.bottom == 0)
        marks.draw(line(0.5))
        marks.draw(line(0.9))
        #expect(marks.strokes.count == 2)
        #expect(abs(marks.bottom - (0.9 + Marks.Nib.thin.reach)) < 1e-9)
        // Between the strokes: nothing, and nothing to undo.
        marks.erase(from: CGPoint(x: 0.5, y: 0.6), to: CGPoint(x: 0.5, y: 0.7))
        #expect(marks.strokes.count == 2)
        // Across both in one swipe, between two touches of it: one change.
        marks.begin()
        marks.erase(from: CGPoint(x: 0.5, y: 0.4), to: CGPoint(x: 0.51, y: 0.7))
        #expect(marks.strokes.count == 1)
        marks.erase(from: CGPoint(x: 0.51, y: 0.7), to: CGPoint(x: 0.5, y: 0.95))
        marks.end()
        #expect(marks.isEmpty)
        marks.undo()
        #expect(marks.strokes.count == 2)
        marks.undo()
        marks.undo()
        #expect(marks.isEmpty && !marks.canUndo)
        marks.undo()
        #expect(marks.isEmpty)
    }

    @Test func leavesOutWhatIsOffTheSheet() {
        var marks = Marks()
        marks.draw([])
        marks.draw([CGPoint(x: -0.05, y: 0.5), CGPoint(x: -0.08, y: 0.6)])
        marks.draw([CGPoint(x: 0.5, y: 21)])
        #expect(marks.isEmpty && !marks.canUndo)
        marks.draw([CGPoint(x: 0.5, y: 19), CGPoint(x: 0.5, y: 22)])
        #expect(marks.bottom == 20)
    }

    @Test func movesStickers() throws {
        var marks = Marks()
        let a = marks.put(check, at: CGPoint(x: 0.5, y: 0.5))
        let b = marks.put(check, at: CGPoint(x: 0.55, y: 0.5))
        #expect(marks.sticker(at: CGPoint(x: 0.5, y: 0.5))?.id == b)
        // The eraser is for the drawing.
        marks.erase(from: CGPoint(x: 0, y: 0.5), to: CGPoint(x: 1, y: 0.5))
        #expect(marks.stickers.count == 2)

        // A drag of many steps is one change, and brings it to the top.
        marks.begin()
        marks.raise(a)
        for _ in 0..<5 { marks.update(a) { $0.move(from: .zero, to: CGPoint(x: 0.02, y: 0.1)) } }
        marks.end()
        #expect(marks.stickers.map(\.id) == [b, a])
        #expect(abs(marks[a]!.center.x - 0.6) < 1e-9 && abs(marks[a]!.center.y - 1) < 1e-9)
        marks.undo()
        #expect(marks.stickers.map(\.id) == [a, b])
        #expect(marks[a]?.center == CGPoint(x: 0.5, y: 0.5))

        // Two fingers: twice as large and a quarter turn about a corner.
        marks.update(a) { $0.move(from: CGPoint(x: 0.4, y: 0.5), to: CGPoint(x: 0.4, y: 0.5), scale: 2, turn: .pi / 2) }
        let turned = try #require(marks[a])
        #expect(turned.width == 0.5)
        #expect(abs(turned.center.x - 0.4) < 1e-9 && abs(turned.center.y - 0.7) < 1e-9)
        // Its size has limits, and its middle stays on the sheet.
        marks.update(a) { $0.move(from: $0.center, to: CGPoint(x: 3, y: -2), scale: 100) }
        #expect(marks[a]?.width == Marks.stickerWidths.upperBound)
        #expect(marks[a]?.center == CGPoint(x: 1, y: 0))
        marks.update(a, limit: 1.2) { $0.move(from: $0.center, to: CGPoint(x: 0.5, y: 9), scale: 0.0001) }
        #expect(marks[a]?.width == Marks.stickerWidths.lowerBound)
        #expect(marks[a]?.center == CGPoint(x: 0.5, y: 1.2))
        marks.remove(a)
        #expect(marks.stickers.map(\.id) == [b])
        marks.undo()
        #expect(marks.stickers.count == 2)
    }

    @Test func aTurnedStickerIsHitWhereItIs() {
        let bar = Marks.Placed(id: UUID(), sticker: check, center: CGPoint(x: 0.5, y: 0.5), width: 0.4, angle: .pi / 4)
        #expect(bar.contains(CGPoint(x: 0.5, y: 0.75)))
        #expect(!bar.contains(CGPoint(x: 0.68, y: 0.68)))
        #expect(bar.contains(CGPoint(x: 0.68, y: 0.68), slop: 0.1))
        #expect(abs(bar.bounds.width - 0.4 * 2.0.squareRoot()) < 1e-9)
    }

    // MARK: The picture

    @Test func noMarksNoPicture() throws {
        #expect(try MarksLayer.png(Marks()) == nil)
    }

    @Test func drawsInkWithNoGrey() throws {
        var marks = Marks()
        // Down across the bands it is drawn in, and on a slant.
        marks.draw([CGPoint(x: 0.25, y: 0.1), CGPoint(x: 0.5, y: 0.6), CGPoint(x: 0.75, y: 1.1)])
        marks.draw([CGPoint(x: 0.1, y: 0.2)])
        let png = try #require(try MarksLayer.png(marks))
        let image = try pixels(png)
        #expect(image.width == 1152)
        #expect(image.height == Int(((1.1 + Marks.Nib.thin.reach) * 1152 / 6).rounded(.up)) * 6)
        #expect(image.all == [black, clear])
        #expect(image.at(576, 691) == black)
        // The dot is as wide as the pen.
        #expect(image.at(114, 230) == black && image.at(119, 230) == black)
        #expect(image.at(120, 230) == clear && image.at(113, 230) == clear)
        // No row of the line is missing where two bands meet.
        for y in 500..<530 { #expect((0..<1152).contains { image.at($0, y) == black }, "row \(y)") }
    }

    @Test func drawsStickersSharpOverTheInk() throws {
        var marks = Marks()
        marks.draw(line(0.25, from: 0.1, to: 0.9))
        marks.put(check, at: CGPoint(x: 0.5, y: 0.25))
        let image = try pixels(try #require(try MarksLayer.png(marks)))
        #expect(image.all == [black, white, clear])
        #expect(image.height == 432)
        // Its corners: 144 pixels each, up to their edges.
        #expect(image.at(434, 146) == black && image.at(574, 286) == black)
        #expect(image.at(578, 146) == white && image.at(718, 280) == white)
        #expect(image.at(434, 292) == white && image.at(574, 430) == white)
        // Clear in the sticker, and the ink under it shows.
        #expect(image.at(600, 400) == clear)
        #expect(image.at(600, 291) == black)
        #expect(image.at(430, 200) == clear)

        // Turned, still with no grey.
        marks.update(marks.stickers[0].id) { $0.angle = 0.4 }
        #expect(try pixels(try #require(try MarksLayer.png(marks))).all == [black, white, clear])
    }

    @Test func keepsAStickersGrays() throws {
        let ctx = try #require(CGContext(data: nil, width: 4, height: 1, bitsPerComponent: 8, bytesPerRow: 16, space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        for (x, gray) in [0, 85, 170, 255].enumerated() {
            let g = CGFloat(gray) / 255
            ctx.setFillColor(red: g, green: g, blue: g, alpha: 1)
            ctx.fill(CGRect(x: x, y: 0, width: 1, height: 1))
        }
        let grays = Sticker(id: "grays", name: "GRAYS", width: 0.5, image: try #require(ctx.makeImage()))
        var marks = Marks()
        marks.put(grays, at: CGPoint(x: 0.5, y: 0.25))
        let image = try pixels(try #require(try MarksLayer.png(marks)))
        #expect(image.all == [clear, black, [85, 85, 85, 255], [170, 170, 170, 255], white])
        #expect(image.at(500, 288) == [85, 85, 85, 255] && image.at(650, 288) == [170, 170, 170, 255])
    }

    @Test(arguments: [384, 576]) func previewsGraysAsTheRendererDithersThem(across: Int) throws {
        let ctx = try #require(CGContext(data: nil, width: 2, height: 1, bitsPerComponent: 8, bytesPerRow: 8, space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        for (x, gray) in [85, 170].enumerated() {
            let g = CGFloat(gray) / 255
            ctx.setFillColor(red: g, green: g, blue: g, alpha: 1)
            ctx.fill(CGRect(x: x, y: 0, width: 1, height: 1))
        }
        var marks = Marks()
        marks.put(Sticker(id: "grays", name: "GRAYS", width: 0.5, image: try #require(ctx.makeImage())), at: CGPoint(x: 0.5, y: 0.25))
        let dots = try #require(MarksDots(marks.stickers[0], across: across))
        #expect(dots.left == across / 4 && dots.width == across / 2)
        func black(from: Int) -> Int {
            (0..<48).reduce(0) { n, y in n + (0..<48).count { dots.pixels[(y * dots.width + from + $0) * 2] == 0 } }
        }
        #expect(black(from: 0) * 64 / (48 * 48) == 48)
        #expect(black(from: dots.width / 2) * 64 / (48 * 48) == 16)
        #expect(Set(dots.pixels) == [0, 255])
    }

    /// One unit of the 192-unit sheet, wherever the line is.
    @Test(arguments: [(384, 2), (576, 3)]) func aLineIsOneUnitThick(across: Int, thick: Int) throws {
        #expect(MarksDots(strokes: [], across: across) == nil)
        for i in 0..<24 {
            let at = 0.5 + CGFloat(i) / 4 / 1152
            let tap = try #require(MarksDots(strokes: [Marks.Stroke(points: [CGPoint(x: at, y: at)])], across: across))
            #expect((0..<tap.width * tap.height).count { tap.pixels[$0 * 2 + 1] == 255 } == thick * thick)
            for down in [false, true] {
                let ends = [0.25, 0.75].map { down ? CGPoint(x: at, y: $0) : CGPoint(x: $0, y: at) }
                let dots = try #require(MarksDots(strokes: [Marks.Stroke(points: ends)], across: across))
                let inked = down
                    ? (0..<dots.width).count { dots.pixels[(dots.height / 2 * dots.width + $0) * 2 + 1] == 255 }
                    : (0..<dots.height).count { dots.pixels[($0 * dots.width + dots.width / 2) * 2 + 1] == 255 }
                #expect(inked == thick, "\(at) \(down)")
                #expect(Set(dots.pixels) == [0, 255])
            }
        }
    }

    @Test(arguments: [(Marks.Nib.thick, 2), (.whiteout, 4)], [2, 3])
    func theWiderNibsAreTwoAndFourUnitsThick(nib: (Marks.Nib, Int), unit: Int) throws {
        let gray: UInt8 = nib.0.isWhite ? 255 : 0
        for i in 0..<24 {
            let at = 0.5 + CGFloat(i) / 4 / 1152
            for down in [false, true] {
                let ends = [0.25, 0.75].map { down ? CGPoint(x: at, y: $0) : CGPoint(x: $0, y: at) }
                let dots = try #require(MarksDots(strokes: [Marks.Stroke(points: ends, nib: nib.0)], across: 192 * unit))
                let middle = down
                    ? (0..<dots.width).map { (dots.height / 2 * dots.width + $0) * 2 }
                    : (0..<dots.height).map { ($0 * dots.width + dots.width / 2) * 2 }
                let inked = middle.filter { dots.pixels[$0 + 1] == 255 }
                #expect(inked.count == nib.1 * unit, "\(at) \(down)")
                #expect(inked.allSatisfy { dots.pixels[$0] == gray })
            }
        }
    }

    @Test func whiteoutCoversWhatIsBeforeItAndNotWhatIsAfter() throws {
        var marks = Marks()
        marks.draw(line(0.5))
        marks.draw([CGPoint(x: 0.5, y: 0.4), CGPoint(x: 0.5, y: 0.6)], with: .whiteout)
        marks.draw(line(0.55))
        // White is ink in the picture sent, as clear would leave what is under
        // it on the sheet.
        let image = try pixels(try #require(try MarksLayer.png(marks)))
        #expect(image.at(400, 576) == [0, 0, 0, 255])
        #expect(image.at(576, 576) == [255, 255, 255, 255])
        #expect(image.at(576, 634) == [0, 0, 0, 255])
        for across in [384, 576] {
            let dots = try #require(MarksDots(strokes: marks.strokes, across: across))
            func at(_ x: CGFloat, _ y: CGFloat) -> [UInt8] {
                let i = ((Int(y * CGFloat(across)) - dots.top) * dots.width + Int(x * CGFloat(across)) - dots.left) * 2
                return [dots.pixels[i], dots.pixels[i + 1]]
            }
            #expect(at(0.35, 0.5) == [0, 255] && at(0.5, 0.5) == [255, 255] && at(0.5, 0.55) == [0, 255])
        }
        // The eraser takes it off, and what was under it is back.
        marks.erase(from: CGPoint(x: 0.48, y: 0.42), to: CGPoint(x: 0.52, y: 0.42))
        #expect(marks.strokes.map(\.nib) == [.thin, .thin])
    }

    @Test func drawsAgainWithThePenLastChosen() throws {
        let c = Composer(content: SharedContent(), store: try store())
        #expect(c.nib == .thin)
        c.draw(with: .thick)
        c.draw(with: .whiteout)
        #expect(c.nib == .whiteout)
        c.stopDrawing()
        #expect(c.nib == .thick && c.pen == .thick)
        c.draw(with: .eraser)
        c.stopDrawing()
        #expect(c.tool == .thick)
    }

    @Test func staysUnderTheLimits() throws {
        var marks = Marks()
        var random = SystemRandomNumberGenerator()
        // A scribble over the whole of the tallest sheet.
        for _ in 0..<400 {
            let y = CGFloat.random(in: 0...20, using: &random)
            marks.draw((0..<40).map { _ in CGPoint(x: .random(in: 0...1, using: &random), y: y + .random(in: 0...1, using: &random)) })
        }
        for y in 1..<20 { marks.put(Sticker.all.first ?? check, at: CGPoint(x: 0.5, y: CGFloat(y))) }
        let png = try #require(try MarksLayer.png(marks))
        #expect(png.count < 2_000_000)
        let source = try #require(CGImageSourceCreateWithData(png as CFData, nil))
        let size = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        #expect(size?[kCGImagePropertyPixelWidth] as? Int == 1152)
        #expect(size?[kCGImagePropertyPixelHeight] as? Int == 23_040)
    }

    // MARK: The sticker files

    @Test func readsTheBundledStickers() throws {
        let stickers = Sticker.all
        #expect(!stickers.isEmpty)
        #expect(Set(stickers.map(\.id)).count == stickers.count)
        for s in stickers {
            #expect(s.name == s.name.uppercased())
            #expect(Marks.stickerWidths.contains(s.width), "\(s.id) is \(s.width) wide")
            // Read, and at one pixel a pixel of the art.
            #expect(s.image.width > 1 && s.image.width <= 192, "\(s.id) is \(s.image.width) pixels wide")
            #expect(abs(s.ratio - CGFloat(s.image.height) / CGFloat(s.image.width)) < 0.001)
        }
    }

    @Test func theFetchedPackReplacesThePublicOne() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("stickers-\(UUID().uuidString)", isDirectory: true)
        let fetched = folder.appendingPathComponent("magiccap.stickerpack", isDirectory: true)
        try FileManager.default.createDirectory(at: fetched, withIntermediateDirectories: true)
        #expect(Sticker.pack(in: folder)?.lastPathComponent == "facsimile.stickerpack")
        try Data(#"{"stickers": []}"#.utf8).write(to: fetched.appendingPathComponent("Contents.json"))
        #expect(Sticker.pack(in: folder)?.lastPathComponent == "magiccap.stickerpack")
        #expect(Sticker.pack(in: nil) == nil)
    }

    /// A wrong one would stretch the sticker.
    @Test func theBundledSizesAreThePictures() throws {
        struct Contents: Decodable {
            struct Properties: Decodable { var filename: String; var width, height: Int }
            var properties: Properties
        }
        let pack = try #require(Sticker.pack(in: Bundle.main.url(forResource: "stickers", withExtension: nil)))
        for sticker in Sticker.all {
            let folder = pack.appendingPathComponent("\(sticker.id).sticker", isDirectory: true)
            let p = try JSONDecoder().decode(Contents.self, from: Data(contentsOf: folder.appendingPathComponent("Contents.json"))).properties
            let size = try #require(Sticker.size(of: folder.appendingPathComponent(p.filename)))
            #expect(size == (p.width, p.height), "\(sticker.id)")
        }
    }

    /// A pack as Xcode writes it: the order, the label, the blown up pixels.
    @Test func readsAPackForMessages() throws {
        let pack = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).stickerpack", isDirectory: true)
        func write(_ text: String, _ path: String) throws {
            let url = pack.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        let large = try #require(CGContext(data: nil, width: 768, height: 768, bitsPerComponent: 8, bytesPerRow: 768 * 4, space: CGColorSpaceCreateDeviceRGB(),
                                           bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        large.interpolationQuality = .none
        large.draw(check.image, in: CGRect(x: 0, y: 0, width: 768, height: 768))
        let blown = try #require(large.makeImage())
        let png = try #require(UIImage(cgImage: blown).pngData())
        for id in ["b", "a"] {
            let label = id == "b" ? #""accessibility-label" : "Bee", "width" : 1536, "height" : 768, "# : ""
            try write(#"{"properties" : {\#(label)"filename" : "\#(id).png"}}"#, "\(id).sticker/Contents.json")
            try png.write(to: pack.appendingPathComponent("\(id).sticker/\(id).png"))
        }
        // One with no picture is left out.
        try write(#"{"properties" : {"filename" : "gone.png"}}"#, "gone.sticker/Contents.json")
        try write(#"{"stickers" : [{"filename" : "b.sticker"}, {"filename" : "gone.sticker"}, {"filename" : "a.sticker"}]}"#, "Contents.json")
        let stickers = Sticker.list(in: pack)
        #expect(stickers.map(\.id) == ["b", "a"])
        #expect(stickers.map(\.name) == ["BEE", "A"])
        // By the size the pack gives, else the picture's.
        #expect(stickers.map(\.width) == [0.5, 0.25])
        #expect(stickers.map(\.ratio) == [0.5, 1])
        #expect(stickers[0].image.width == 2 && stickers[0].image.height == 2)
    }

    @Test func anEmptyPackHidesStickers() throws {
        let pack = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).stickerpack", isDirectory: true)
        try FileManager.default.createDirectory(at: pack, withIntermediateDirectories: true)
        try Data(#"{"stickers": []}"#.utf8).write(to: pack.appendingPathComponent("Contents.json"))
        #expect(Sticker.list(in: pack).isEmpty)
        #expect(!Composer(content: SharedContent(), store: try store(), stickers: Sticker.list(in: pack)).showsStickers)
        #expect(Composer(content: SharedContent(), store: try store(), stickers: [check]).showsStickers)
        #expect(Sticker.list(in: nil).isEmpty)
    }

    // MARK: The payload

    @Test func theLayerIsLastInTheArticle() {
        let styles = [PhotoStyle(method: .atkinson), PhotoStyle(method: .dbs, levels: true)]
        let html = Payload.html(form: .form("stamp"), re: "Hi", message: "There.", photos: styles, layer: true)
        #expect(html.hasSuffix("<img src=\"photo:1\" data-dither=\"dbs\" data-levels>\n<img src=\"photo:2\" data-layer=\"\">\n</article>"))
        #expect(Payload.html(form: .none, re: nil, message: nil, photos: [], layer: true)
            == "<article>\n<h1>\u{2060}</h1>\n<p>\u{2060}</p>\n<img src=\"photo:0\" data-layer=\"\">\n</article>")
        #expect(!Payload.html(form: .form("stamp"), re: "Hi", message: "There.", photos: styles).contains("data-layer"))
    }

    @Test func goesOutAfterThePhotos() throws {
        let c = Composer(content: SharedContent(images: [UIImage(cgImage: check.image)]), store: try store())
        c.form = .none
        let plain = try c.outgoing()
        #expect(plain.photos.map(\.type) == ["image/jpeg"])
        c.marks.draw(line(0.5))
        #expect(!c.coverIsEmpty)
        let drawn = try c.outgoing()
        #expect(drawn.photos.map(\.type) == ["image/jpeg", "image/png"])
        #expect(drawn.photos.last?.data == (try MarksLayer.png(c.marks)))
        #expect(drawn.html == plain.html
            .replacingOccurrences(of: "<article>\n", with: "<article>\n<h1>\(Payload.blank)</h1>\n<p>\(Payload.blank)</p>\n")
            .replacingOccurrences(of: "</article>", with: "<img src=\"photo:1\" data-layer=\"\">\n</article>"))
        // Taken back, the payload is what it was.
        c.undo()
        #expect(try c.outgoing().html == plain.html)
        // The sheet's own four photos are apart from it.
        c.marks.draw(line(0.5))
        #expect(c.photoLimit == 4)
    }

    @Test func overAnAttachedFax() throws {
        let photo = FaxSource.Photo(data: try #require(UIImage(cgImage: check.image).pngData()), type: "image/png")
        func composer(photos: Int) throws -> Composer {
            let html = "<article><p>One.</p>\((0..<photos).map { "<img src=\"photo:\($0)\">" }.joined())</article>"
            let source = FaxSource(transmission: ["html": html, "photos": photos], photos: Array(repeating: photo, count: photos))
            let c = Composer(content: SharedContent(), attachment: FaxAttachment(.again, source: source), store: try store())
            c.addCover()
            c.form = .none
            return c
        }
        let c = try composer(photos: 5)
        #expect(c.coverIsEmpty && c.photoLimit == 3 && c.takesMarks)
        c.marks.draw(line(0.5))
        #expect(!c.coverIsEmpty && c.photoLimit == 2)
        #expect(AttachedKey(composer: c).covered)
        let content = try c.outgoing()
        #expect(content.photos.map(\.type) == Array(repeating: "image/png", count: 6))
        #expect(content.html.hasPrefix("<article>\n<h1>\u{2060}</h1>\n<p>\u{2060}</p>\n<img src=\"photo:0\" data-layer=\"\">\n</article><article data-attached=\"again\""))
        #expect(content.html.contains("<img src=\"photo:1\">"))
        // Kept with the cover, and not sent without it.
        c.draw(with: .eraser)
        c.removeCover()
        #expect(!c.isDrawing && c.tool == .thin)
        #expect(!(try c.outgoing().html.contains("data-layer")))
        c.addCover()
        #expect(!c.marks.isEmpty)

        // Eight photos leave no place.
        #expect(!(try composer(photos: 8)).takesMarks)
        // Nor does UNDO bring marks back once photos have it.
        let full = try composer(photos: 7)
        full.marks.draw(line(0.5))
        #expect(full.photosLeft == 0)
        full.marks.erase(from: CGPoint(x: 0.5, y: 0.4), to: CGPoint(x: 0.5, y: 0.6))
        full.content.photos = [.init(source: UIImage(cgImage: check.image))]
        #expect(!full.takesMarks && !full.canUndo)
        full.undo()
        #expect(full.marks.isEmpty)
    }

    @Test func putsAStickerOnTheMiddleShowing() throws {
        let c = Composer(content: SharedContent(), store: try store(), stickers: [check])
        c.middles[c.form] = CGPoint(x: 0.5, y: 1.3)
        c.draw(with: .thin)
        c.put(check)
        let id = try #require(c.selected)
        #expect(c.marks[id]?.center == CGPoint(x: 0.5, y: 1.3))
        #expect(c.marks[id]?.width == 0.25)
        c.undo()
        #expect(c.selected == nil && c.marks.isEmpty)
    }

    /// Let go over the sheet it goes on there; anywhere else it does not.
    @Test func putsACarriedStickerWhereItIsLetGo() throws {
        let c = Composer(content: SharedContent(), store: try store(), stickers: [check])
        c.lifted = .init(sticker: check, at: .zero, place: CGPoint(x: 0.3, y: 0.9), paper: 300)
        c.drop()
        let id = try #require(c.selected)
        #expect(c.marks[id]?.center == CGPoint(x: 0.3, y: 0.9))
        #expect(c.lifted == nil)
        c.lifted = .init(sticker: check, at: .zero, place: nil, paper: 300)
        c.drop()
        #expect(c.marks.stickers.count == 1 && c.lifted == nil)
    }

    /// The renderer draws it where it was drawn, on a sheet with no words.
    @Test func printsWhereItWasDrawn() async throws {
        let c = Composer(content: SharedContent(), store: try store())
        c.form = .none
        c.marks.draw([CGPoint(x: 0.25, y: 1.5), CGPoint(x: 0.75, y: 1.5)])
        c.marks.put(check, at: CGPoint(x: 0.5, y: 0.8))
        let content = try c.outgoing()
        for dots in [384, 576] {
            let t = CoverInput(composer: c).transmission(html: content.html, photos: content.photos.count, date: Date())
            let bitmap = try await FaxRenderer.shared.render(transmission: t, photos: content.dataURLs, dots: dots).bitmap
            func dot(_ x: CGFloat, _ y: CGFloat) -> UInt8 { bitmap.pixels[Int(y * CGFloat(dots)) * dots + Int(x * CGFloat(dots))] }
            #expect(dot(0.5, 1.5) == 0 && dot(0.3, 1.5) == 0)
            #expect(dot(0.5, 1.45) == 255 && dot(0.2, 1.5) == 255)
            #expect(dot(0.4, 0.7) == 0 && dot(0.6, 0.7) == 255)
            // The sheet ends under the line.
            // The layer ends on a multiple of 6 pixels, 3 dots at 576.
            #expect((0...3).contains(bitmap.height - Int(((1.5 + Marks.Nib.thin.reach) * CGFloat(dots)).rounded(.up))))
        }
    }

    /// Marks are kept from the sheet's top, so the sheet that prints has to be
    /// the one they were put on, with the RE line and the message empty too.
    @Test func printsTheSheetItWasWrittenOn() async throws {
        #expect(!Payload.html(form: .form("routing"), re: nil, message: nil, photos: [], layer: true).contains("<h1>"))
        #expect(!Payload.html(form: .form("stamp"), re: nil, message: nil, photos: []).contains(Payload.blank))
        let c = Composer(content: SharedContent(), store: try store())
        c.marks.draw([CGPoint(x: 0.4, y: 0.1), CGPoint(x: 0.6, y: 0.1)])
        for form in FaxForm.all where form != .none {
            // Both widths where the message has a label or a box; each drawing takes a second.
            for dots in ["standard", "banner"].contains(form.id) ? [384, 576] : [384] {
                c.form = form
                let input = CoverInput(composer: c), date = Date()
                let written = try #require(try await FaxRenderer.shared.render(transmission: input.transmission(form: form, date: date), photos: [], dots: dots, fields: true).fields)
                let line = try #require(written.message?.style.line)
                for (re, message) in [("", ""), ("Lunch", "Hi")] {
                    c.re = re
                    c.typed = message
                    let content = try c.outgoing()
                    let t = input.transmission(html: content.html, photos: content.photos.count, date: date)
                    let printed = try #require(try await FaxRenderer.shared.render(transmission: t, photos: content.dataURLs, dots: dots, fields: true).fields)
                    #expect(printed.height == written.height(content: line), "\(form.id) at \(dots), RE \(re), message \(message)")
                    #expect(printed.message?.box.y == written.cut, "\(form.id) at \(dots), RE \(re), message \(message)")
                }
            }
        }
    }

    // MARK: Sent, and again

    @Test func keptAndSentAgainAsItWas() async throws {
        let server = try await FakeIpp.api(#"{"ref":"FX-000031","transmissions":[]}"#)
        defer { server.stop() }
        let store = try store()
        try store.saveConfig(MachineConfig(server: "http://127.0.0.1:\(server.port)", name: "Margot", number: "+15105550142",
                                           machineID: "m", token: "t", handle: "4M8RZT2KQB"))
        let c = Composer(content: SharedContent(), recipient: Recipient(name: "June", number: "+14155550199"), store: store)
        c.form = .form("stamp")
        c.marks.draw(line(0.5))
        await c.send()
        FaxLineSound.shared.stop()
        #expect(c.state == .sent(ref: "FX-000031"))
        let png = try #require(try MarksLayer.png(c.marks))
        #expect(server.calls.map(\.type) == ["image/png", "application/json"])
        #expect(server.calls.first?.body == png)
        let sent = try #require(store.listSent().first)
        #expect(sent.photoTypes == ["image/png"])
        let source = try #require(store.sentSource(sent))
        #expect(source.photos == [FaxSource.Photo(data: png, type: "image/png")])
        #expect(source.dataURLs.first?.hasPrefix("data:image/png;base64,") == true)
        // SEND AGAIN is the same bytes; FORWARD keeps the layer with its fax.
        #expect(try FaxAttachment(.again, source: source).content().photos == source.photos)
        let forward = try FaxAttachment(.forward, source: source).content()
        #expect(forward.photos == source.photos)
        #expect(forward.html.hasPrefix("<article></article><article data-attached=\"forward\" data-form=\"stamp\""))
        #expect(forward.html.hasSuffix("<img src=\"photo:0\" data-layer=\"\">\n</article>"))
    }
}
