import Foundation
import Testing
@testable import Facsimile

struct PrintRetryTests {
    /// Enough zeros to fill out the largest GS ( L, whose p is 16 bits; all of them NUL.
    @Test func finishingFillsTheLargestStoredBand() {
        #expect(RasterJobs.finishCutShort.count == 0xFFFF)
        #expect(RasterJobs.finishCutShort.allSatisfy { $0 == 0 })
        #expect(10 + RasterJobs.bandRows(rowBytes: 72) * 72 <= RasterJobs.finishCutShort.count)
    }

    @Test func aFaxThatDidNotPrintIsTriedAgainAfter5Then15SecondsThenEachMinute() {
        #expect([0, 1, 2, 3, 9].map(PrintOnce.retryDelay) == [5, 5, 15, 60, 60])
    }
}
