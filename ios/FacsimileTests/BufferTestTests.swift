#if DEBUG
import Testing
@testable import Facsimile

struct BufferTestTests {
    /// 32 KB at 576 dots: 448 rows (32,256 bytes) a band, p = 32,266 = 0x7E0A.
    @Test func twoBandsOfTheGivenSize() {
        #expect(BufferTest.kb32.bandRows == 448)
        #expect(BufferTest.kb16.bandRows == 224)
        #expect(BufferTest.kb24.bandRows == 336)
        #expect(BufferTest.kb48.bandRows == 680)
        let job = BufferTest.kb32.job
        let header: [UInt8] = [0x1D, 0x28, 0x4C, 0x0A, 0x7E, 0x30, 0x70, 0x30, 0x01, 0x01, 0x31, 0x40, 0x02, 0xC0, 0x01]
        var stores = 0
        var from = job.startIndex
        while let r = job[from...].firstRange(of: header) { stores += 1; from = r.upperBound }
        #expect(stores == 2)
        var prints = 0
        from = job.startIndex
        while let r = job[from...].firstRange(of: RasterJobs.printStored) { prints += 1; from = r.upperBound }
        #expect(prints == 2)
        #expect(Array(job.prefix(2)) == RasterJobs.receiptHeader)
        #expect(Array(job.suffix(7)) == RasterJobs.receiptFooter)
    }

    /// 64 KB fits one GS ( L; 96 KB and up go in one GS 8 L. 162 KB is
    /// 2,250 rows: p = 162,010 = 0x0278DA.
    @Test func largeBandsAreOneBlock() {
        #expect(BufferTest.kb64.bands == 1)
        #expect(BufferTest.kb64.bandRows == 904)
        #expect(BufferTest.kb64.job.firstRange(of: [0x1D, 0x28, 0x4C, 0x4A, 0xFE]) != nil)
        #expect(BufferTest.kb96.bandRows == 1360)
        let job = BufferTest.kb162.job
        let header: [UInt8] = [0x1D, 0x38, 0x4C, 0xDA, 0x78, 0x02, 0x00, 0x30, 0x70, 0x30, 0x01, 0x01, 0x31, 0x40, 0x02, 0xCA, 0x08]
        let at = try! #require(job.firstRange(of: header))
        #expect(Array(job[(at.upperBound + 162_000)..<(at.upperBound + 162_007)]) == RasterJobs.printStored)
        #expect(job.firstRange(of: [0x1D, 0x28, 0x4C, 0x0A]) == nil)
    }

    /// The dark band is the same size as the 64 KB one, about 40% black,
    /// against under 5% for the plain one.
    @Test func theDarkBandIsDarkAndTheSameSize() {
        #expect(BufferTest.kb64Dark.bandRows == BufferTest.kb64.bandRows)
        #expect(BufferTest.kb64Dark.job.count - BufferTest.kb64.job.count == "ONE 64 KB BAND, DARK".count * 2 - "ONE 64 KB BAND".count * 2)
        func black(_ t: BufferTest) -> Double {
            Double(t.pattern.reduce(0) { $0 + $1.nonzeroBitCount }) / Double(t.pattern.count * 8)
        }
        #expect(black(.kb64Dark) > 0.3 && black(.kb64Dark) < 0.5)
        #expect(black(.kb64) < 0.05)
    }

    @Test func barsMarkEachBandAndTheEnd() {
        let t = BufferTest.kb16
        let image = t.pattern
        func row(_ y: Int) -> ArraySlice<UInt8> { image[(y * 72)..<((y + 1) * 72)] }
        #expect(row(0).allSatisfy { $0 == 0xFF })
        #expect(row(t.bandRows).allSatisfy { $0 == 0xFF })
        #expect(row(t.rows - 1).allSatisfy { $0 == 0xFF })
        #expect(!row(100).allSatisfy { $0 == 0xFF })
        #expect(image[100 * 72] & 0xF0 == 0xF0)
    }
}
#endif
