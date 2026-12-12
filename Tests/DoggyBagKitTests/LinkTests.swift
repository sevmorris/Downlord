import XCTest
@testable import DoggyBagKit

final class LinkTests: XCTestCase {
    private let page = URL(string: "https://takeout.google.com/takeout/download?j=abc-1&i=20&user=99&rapt=SECRET")!

    func testReadsTakeoutLinks() {
        let link = TakeoutLink(page, hosts: .google)
        XCTAssertEqual(link?.job, "abc-1")
        XCTAssertEqual(link?.index, 20)
        XCTAssertEqual(link?.partID, "abc-1#20")
        XCTAssertNotNil(TakeoutLink(URL(string: "https://takeout-download.usercontent.google.com/download/x.zip?j=a&i=0")!, hosts: .google))
    }

    func testIgnoresLookalikes() {
        for address in ["https://takeout.google.com.evil.example/takeout/download?j=a&i=1",
                        "https://evilusercontent.google.com.example/download/x.zip?j=a&i=1",
                        "https://takeout.google.com/manage?j=a&i=1",
                        "https://takeout.google.com/takeout/download?i=1",
                        "https://takeout.google.com/takeout/download?j=a&i=-1"] {
            XCTAssertNil(TakeoutLink(URL(string: address)!, hosts: .google), address)
        }
    }

    func testPasswordProofIsRemoved() {
        XCTAssertFalse(TakeoutLink.withoutProof(page).absoluteString.contains("SECRET"))
        XCTAssertTrue(TakeoutLink.withoutProof(page).absoluteString.contains("user=99"))
    }

    func testSiblingChangesOnlyTheIndex() {
        let sibling = TakeoutLink(TakeoutLink(page, hosts: .google)!.sibling(3), hosts: .google)
        XCTAssertEqual(sibling?.index, 3)
        XCTAssertEqual(sibling?.job, "abc-1")
    }

    func testPredictsNames() {
        XCTAssertEqual(PartName.predict(index: 49, from: "takeout-20261212T072434Z-1-021.zip", at: 20), "takeout-20261212T072434Z-1-050.zip")
        XCTAssertEqual(PartName.predict(index: 999, from: "takeout-20261212T072434Z-1-021.zip", at: 20), "takeout-20261212T072434Z-1-1000.zip")
        XCTAssertNil(PartName.predict(index: 1, from: "takeout-20261212T072434Z-1-021.zip", at: 4), "number doesn't match the index")
        XCTAssertNil(PartName.predict(index: 1, from: "takeout.zip", at: 0))
    }

    func testNamesCannotLeaveTheFolder() {
        XCTAssertEqual(PartName.safe("../../.ssh/config"), "config")
        XCTAssertEqual(PartName.safe("..\\x.zip"), "-x.zip")
        XCTAssertEqual(PartName.safe(".hidden"), "hidden")
        XCTAssertNil(PartName.safe(".."))
    }

    func testContentRange() {
        XCTAssertEqual(Transfer.contentRange("bytes 5-9/10")?.start, 5)
        XCTAssertEqual(Transfer.contentRange("bytes 5-9/10")?.total, 10)
        XCTAssertNil(Transfer.contentRange("bytes 5-9/*")?.total)
        XCTAssertNil(Transfer.contentRange("5-9"))
    }
}
