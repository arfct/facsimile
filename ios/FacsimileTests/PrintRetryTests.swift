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

    @Test func aDropOrAStallIsTriedAgainAndABadFaxIsNot() {
        #expect(Machine.printRetries == [nil, 5, 15])
        #expect(Machine.retriesPrint(after: PrinterError.disconnected))
        #expect(Machine.retriesPrint(after: PrinterError.stalled))
        #expect(Machine.retriesPrint(after: PrinterError.notConnected))
        #expect(!Machine.retriesPrint(after: PrinterError.badImage))
        #expect(!Machine.retriesPrint(after: PrinterError.notChosen))
    }
}
