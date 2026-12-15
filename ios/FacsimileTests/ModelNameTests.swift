import Foundation
import Testing
@testable import Facsimile

struct ModelNameTests {
    @Test func advertisedNamesGetMakerAndModel() {
        #expect(CatProtocol.Profile.modelName(advertised: "TM-m30III") == "NETUM NT-861")
        #expect(CatProtocol.Profile.modelName(advertised: "NT-861") == "NETUM NT-861")
        #expect(CatProtocol.Profile.modelName(advertised: "NETUM-BT") == "NETUM NT-861")
        #expect(CatProtocol.Profile.modelName(advertised: "M02 Pro") == "PHOMEMO M02 PRO")
        #expect(CatProtocol.Profile.modelName(advertised: "M02S") == "PHOMEMO M02S")
        #expect(CatProtocol.Profile.modelName(advertised: "M02X") == "PHOMEMO M02X")
        #expect(CatProtocol.Profile.modelName(advertised: "M02") == "PHOMEMO M02")
        #expect(CatProtocol.Profile.modelName(advertised: "T02") == "PHOMEMO T02")
    }

    @Test func otherNamesShowAsTheyAre() {
        #expect(CatProtocol.Profile.modelName(advertised: "P1-85F9") == nil)
        #expect(CatProtocol.Profile.modelName(advertised: "Stone Printer") == nil)
        #expect(CatProtocol.Profile.modelName(advertised: "ESC/POS PRINTER") == nil)
        #expect(PrinterChoice(id: UUID(), name: "P1-85F9").displayName == "P1-85F9")
        let netum = PrinterChoice(id: UUID(), name: "TM-m30III")
        #expect(netum.displayName == "NETUM NT-861")
        // The saved name stays the advertised one: the profile is matched from it.
        #expect(netum.name == "TM-m30III")
    }
}
