import CoreGraphics
import Testing
@testable import Facsimile

/// Where the roll comes to rest (`RollView.detent`); the gap is 28, so a detent sits 14 above a fax's top.
struct RollDetentTests {
    let tops: [CGFloat] = [0, 600, 1400]

    @Test func nearATopSettlesOnIt() {
        #expect(RollView.detent(proposed: 640, tops: tops, bottom: 2000, capture: 200) == 586)
        #expect(RollView.detent(proposed: 450, tops: tops, bottom: 2000, capture: 200) == 586)
    }

    @Test func farFromEveryDetentStays() {
        #expect(RollView.detent(proposed: 1000, tops: tops, bottom: 2000, capture: 200) == 1000)
    }

    @Test func theSlotIsADetent() {
        #expect(RollView.detent(proposed: 1900, tops: tops, bottom: 2000, capture: 200) == 2000)
        #expect(RollView.detent(proposed: 2000, tops: tops + [1990], bottom: 2000, capture: 200) == 2000)
    }

    @Test func theFirstFaxStopsAtTheTopOfTheRoll() {
        #expect(RollView.detent(proposed: 50, tops: tops, bottom: 2000, capture: 200) == 0)
    }
}
