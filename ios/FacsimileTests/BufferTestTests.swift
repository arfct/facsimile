#if DEBUG
import Testing
@testable import Facsimile

struct BufferTestTests {
    /// GS 8 L carries p in 4 bytes: 2,250 rows of 72 bytes is p = 162,010 = 0x0278DA.
    @Test func theWholeFaxIsOneGs8LBlock() {
        let job = BufferTest.fax.job
        let header: [UInt8] = [0x1D, 0x38, 0x4C, 0xDA, 0x78, 0x02, 0x00, 0x30, 0x70, 0x30, 0x01, 0x01, 0x31, 0x40, 0x02, 0xCA, 0x08]
        let at = try! #require(job.firstRange(of: header))
        let end = at.upperBound + 162_000
        #expect(Array(job[end..<(end + 7)]) == RasterJobs.printStored)
        #expect(job.firstRange(of: [0x1D, 0x28, 0x4C, 0x02, 0x00, 0x30, 0x32]) == end..<(end + 7))
        #expect(Array(job.prefix(2)) == RasterJobs.receiptHeader)
        #expect(Array(job.suffix(7)) == RasterJobs.receiptFooter)
    }

    @Test func barsBordersAndCounts() {
        let image = BufferTest.pattern(rows: 300)
        #expect(image.count == 300 * 72)
        #expect(image[0..<72].allSatisfy { $0 == 0xFF })
        #expect(image[(250 * 72)..<(251 * 72)].allSatisfy { $0 == 0xFF })
        #expect(image[8 * 72] & 0xF0 == 0xF0)
        #expect(image[9 * 72 - 1] & 0x0F == 0x0F)
        #expect(BufferTest.fax.bars == 9)
        #expect(BufferTest.double.bars == 18)
        #expect(BufferTest.small.bars == 1)
        // The comparison sends 3 bands of at most 904 rows.
        let bands = BufferTest.bands.job
        var count = 0
        var from = bands.startIndex
        while let r = bands[from...].firstRange(of: RasterJobs.printStored) { count += 1; from = r.upperBound }
        #expect(count == 3)
    }
}
#endif
