import Foundation
import Testing
@testable import Facsimile

/// Reader codes and the links a reader's QR code opens
/// (docs/plans/2026-12-13-reader-pairing.md, decisions 5 and 6).
struct ReaderCodeTests {
    @Test func typedCodesIgnoreCaseSpacesAndHyphens() {
        for typed in ["ABCD-EFGH", "abcdefgh", "abcd efgh", " Ab-Cd Ef-Gh ", "ABCD\u{00A0}EFGH", "ABCD--EFGH"] {
            #expect(ReaderCode(typed)?.value == "ABCDEFGH", "\(typed)")
        }
        #expect(ReaderCode("ab23-z9q7")?.display == "AB23-Z9Q7")
    }

    @Test func codesOutsideTheAlphabetOrLengthAreRefused() {
        // I, O, 0 and 1 are not in the alphabet.
        for bad in ["", "ABCD-EFG", "ABCD-EFGHJ", "ABCD-EFGI", "ABCD-EFGO", "ABCD-EFG0", "ABCD-EFG1",
                    "ABCD_EFGH", "ABCD.EFGH", "ÀBCD-EFGH", "ABCD-EFG?"] {
            #expect(ReaderCode(bad) == nil, "\(bad)")
        }
    }

    @Test func everyAlphabetCharacterIsAccepted() {
        let all = Array("ABCDEFGHJKLMNPQRSTUVWXYZ23456789")
        #expect(all.count == 32)
        for start in stride(from: 0, to: all.count, by: 8) {
            let code = String(all[start..<start + 8])
            #expect(ReaderCode(code.lowercased())?.value == code)
        }
    }

    @Test func linksGiveTheirCode() {
        let links = [
            "https://facsimile.fyi/r/ABCD-EFGH",
            "https://facsimile.fyi/r/abcd-efgh/",
            "HTTPS://FACSIMILE.FYI/R/ABCDEFGH",
            "https://facsimile.fyi/r/ABCD%20EFGH",
            "https://facsimile.fyi/r/ABCD-EFGH?from=qr",
            "facsimile://r/ABCD-EFGH",
            "FACSIMILE://R/abcdefgh",
            "  https://facsimile.fyi/r/ABCD-EFGH\n",
        ]
        for link in links {
            #expect(ReaderCode.parse(link)?.display == "ABCD-EFGH", "\(link)")
        }
    }

    @Test func otherLinksAreNotReaderCodes() {
        let links = [
            "https://facsimile.fyi/r/",
            "https://facsimile.fyi/r/ABCD-EFG",
            "https://facsimile.fyi/r/ABCD-EFGH/MORE",
            "https://example.com/r/ABCD-EFGH",
            "http://facsimile.fyi/r/ABCD-EFGH",
            "https://facsimile.fyi/to/ABCD-EFGH",
            "https://facsimile.fyi/to/7K3M9QXA2F/MARGOT",
            "facsimile://to/7K3M9QXA2F",
            "facsimile:///r/ABCD-EFGH",
            "mailto:r@facsimile.fyi",
        ]
        for link in links {
            #expect(ReaderCode.parse(link) == nil, "\(link)")
        }
    }

    @Test func aReaderLinkIsNotAPersonLink() {
        // Eight characters can never be a 10-character handle, so the two
        // parsers never both claim a link.
        #expect(DeepLink.parse("https://facsimile.fyi/r/ABCD-EFGH") == nil)
        #expect(DeepLink.parse("facsimile://r/ABCD-EFGH") == nil)
    }
}
