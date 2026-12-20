import CoreGraphics
import Testing
import UIKit
@testable import Facsimile

/// docs/plans/2026-12-19-photo-crop.md: the ratios, zoom, ratio changes,
/// and the crop cut from a source.
struct PhotoCropTests {
    private let landscape = 4032.0 / 3024.0
    private let portrait = 3024.0 / 4032.0

    /// The rectangle's shape in pixels, for a source of aspect `a`.
    private func pixelAspect(_ c: PhotoCrop, _ a: Double) -> Double { c.width / c.height * a }

    private func inside(_ c: PhotoCrop) -> Bool {
        let e = 1e-9
        return c.x >= -e && c.y >= -e && c.x + c.width <= 1 + e && c.y + c.height <= 1 + e
    }

    @Test func ratiosInTheScreensOrder() {
        #expect(PhotoCrop.Ratio.allCases.map(\.displayName) == ["ORIGINAL", "1:1", "4:3", "3:4", "16:9", "9:16"])
        #expect(PhotoCrop().ratio == .original)
    }

    @Test func originalAtZoomOneIsTheWholePhoto() {
        let c = PhotoCrop.make(.original, zoom: 1, center: CGPoint(x: 0.5, y: 0.5), source: landscape)
        #expect(abs(c.x) < 1e-12 && abs(c.y) < 1e-12)
        #expect(abs(c.width - 1) < 1e-12 && abs(c.height - 1) < 1e-12)
        #expect(c.ratio == .original)
        #expect(abs(c.zoom(source: landscape) - 1) < 1e-12)
    }

    @Test(arguments: PhotoCrop.Ratio.allCases)
    func zoomOneIsTheLargestRectangleCentred(_ ratio: PhotoCrop.Ratio) {
        for a in [landscape, portrait, 1.0, 9.0 / 19.5] {
            let c = PhotoCrop.make(ratio, zoom: 1, center: CGPoint(x: 0.5, y: 0.5), source: a)
            #expect(abs(pixelAspect(c, a) - ratio.aspect(source: a)) < 1e-9)
            // Largest: it touches both sides of one axis.
            #expect(abs(c.width - 1) < 1e-9 || abs(c.height - 1) < 1e-9)
            #expect(abs(c.center.x - 0.5) < 1e-9 && abs(c.center.y - 0.5) < 1e-9)
            #expect(inside(c))
        }
    }

    @Test func squareOfALandscapePhoto() {
        let c = PhotoCrop.make(.square, zoom: 1, center: CGPoint(x: 0.5, y: 0.5), source: landscape)
        #expect(abs(c.height - 1) < 1e-12)
        #expect(abs(c.width - 0.75) < 1e-12)
        #expect(abs(c.x - 0.125) < 1e-12)
    }

    @Test func zoomRunsFromOneToThree() {
        let three = PhotoCrop.make(.square, zoom: 3, center: CGPoint(x: 0.5, y: 0.5), source: landscape)
        #expect(abs(three.width - 0.25) < 1e-12 && abs(three.height - 1.0 / 3) < 1e-12)
        #expect(abs(three.zoom(source: landscape) - 3) < 1e-9)
        let over = PhotoCrop.make(.square, zoom: 7, center: CGPoint(x: 0.5, y: 0.5), source: landscape)
        #expect(over == three)
        let under = PhotoCrop.make(.square, zoom: 0.2, center: CGPoint(x: 0.5, y: 0.5), source: landscape)
        #expect(abs(under.zoom(source: landscape) - 1) < 1e-9)
    }

    @Test func movingStopsAtTheEdges() {
        let c = PhotoCrop.make(.square, zoom: 2, center: CGPoint(x: 0.5, y: 0.5), source: landscape)
        let far = c.moved(by: 5, -5, source: landscape)
        #expect(abs(far.x + far.width - 1) < 1e-12)
        #expect(abs(far.y) < 1e-12)
        #expect(abs(far.zoom(source: landscape) - 2) < 1e-9)
        let back = far.moved(by: -0.1, 0.1, source: landscape)
        #expect(abs(back.x - (far.x - 0.1)) < 1e-12)
        #expect(abs(back.y - 0.1) < 1e-12)
    }

    @Test func changingTheRatioKeepsCentreAndZoom() {
        let c = PhotoCrop.make(.square, zoom: 2, center: CGPoint(x: 0.4, y: 0.45), source: landscape)
        let wide = c.with(.wide, source: landscape)
        #expect(wide.ratio == .wide)
        #expect(abs(wide.zoom(source: landscape) - 2) < 1e-9)
        #expect(abs(wide.center.x - 0.4) < 1e-9 && abs(wide.center.y - 0.45) < 1e-9)
        #expect(abs(pixelAspect(wide, landscape) - 16.0 / 9.0) < 1e-9)
    }

    @Test func changingTheRatioPullsTheRectangleBackInside() {
        // A square in the corner, then 9:16, which is full height at zoom 1.
        let corner = PhotoCrop.make(.square, zoom: 3, center: CGPoint(x: 0, y: 0), source: landscape)
        #expect(abs(corner.x) < 1e-12 && abs(corner.y) < 1e-12)
        let tall = corner.with(.tall, source: landscape).zoomed(to: 1, source: landscape)
        #expect(inside(tall))
        #expect(abs(tall.height - 1) < 1e-9 && abs(tall.y) < 1e-12)
        #expect(abs(tall.x) < 1e-12)
    }

    @Test func resetIsOriginalAtZoomOne() {
        #expect(PhotoCrop.none == PhotoCrop.make(.original, zoom: 1, center: CGPoint(x: 0.3, y: 0.9), source: portrait))
        #expect(PhotoCrop.none.isNone)
    }

    // MARK: Cutting

    private func image(width: Int, height: Int) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).image { ctx in
            // The left half black, the right white.
            UIColor.white.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
            UIColor.black.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
        }
    }

    @Test func aZoomedSquareIsCutAndScaledTo576() {
        let source = image(width: 1728, height: 1296)
        let c = PhotoCrop.make(.square, zoom: 1, center: CGPoint(x: 0.5, y: 0.5), source: 1728.0 / 1296.0)
        let out = ImageScaler.cropped(source, to: c)
        #expect(out.size == CGSize(width: 576, height: 576))
        #expect(out.scale == 1)
        let three = PhotoCrop.make(.square, zoom: 3, center: CGPoint(x: 0.5, y: 0.5), source: 1728.0 / 1296.0)
        // 432 pixels square in the source: not enlarged.
        #expect(ImageScaler.cropped(source, to: three).size == CGSize(width: 432, height: 432))
    }

    @Test func theCutIsTheRectanglesPixels() throws {
        let source = image(width: 1000, height: 500)
        // The right quarter: all white.
        let right = PhotoCrop(ratio: .square, x: 0.75, y: 0.25, width: 0.25, height: 0.5)
        let out = ImageScaler.cropped(source, to: right)
        let lum = Dither.luminance(out, width: 384)
        let values = try #require(lum).lum
        #expect(values.allSatisfy { $0 > 250 })
        let left = PhotoCrop(ratio: .square, x: 0, y: 0.25, width: 0.25, height: 0.5)
        let dark = try #require(Dither.luminance(ImageScaler.cropped(source, to: left), width: 384)).lum
        #expect(dark.allSatisfy { $0 < 5 })
    }

    @Test func noCropIsTheScaledPhoto() {
        let source = image(width: 1728, height: 2304)
        #expect(ImageScaler.cropped(source, to: .none).size == ImageScaler.scaled(source).size)
    }

    // MARK: Sources

    @Test func sourceWidths() {
        #expect(ImageScaler.sourceWidth(width: 8064, height: 6048) == 1728)
        #expect(ImageScaler.sourceWidth(width: 3024, height: 4032) == 1728)
        #expect(ImageScaler.sourceWidth(width: 1000, height: 800) == 1000)
        // A tall screenshot: under the pixel cap, but never under 576.
        #expect(ImageScaler.sourceWidth(width: 1179, height: 2556) == 1179)
        let tall = ImageScaler.sourceWidth(width: 1179, height: 5000)
        #expect(tall == 968 && tall * tall * 5000 / 1179 <= ImageScaler.sourcePixels)
        #expect(ImageScaler.sourceWidth(width: 1179, height: 20000) == 576)
    }

    @Test func aPhotoKeepsItsSourceAndCrops() {
        var photo = SharedContent.Photo(source: image(width: 1728, height: 1296))
        #expect(photo.image.size == CGSize(width: 576, height: 432))
        let before = photo.image
        photo.setCrop(.make(.tall, zoom: 1, center: CGPoint(x: 0.5, y: 0.5), source: photo.aspect))
        #expect(photo.image !== before)
        // 729 × 1296 in the source, scaled to 576 wide.
        #expect(photo.image.size == CGSize(width: 576, height: 1024))
        let same = photo.image
        photo.setCrop(photo.crop)
        #expect(photo.image === same)
    }
}
