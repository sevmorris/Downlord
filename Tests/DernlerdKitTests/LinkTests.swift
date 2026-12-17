import XCTest
@testable import DernlerdKit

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

    func testChecksumsByLength() {
        XCTAssertEqual(Checksum(String(repeating: "a", count: 32))?.algorithm, .md5)
        XCTAssertEqual(Checksum(String(repeating: "a", count: 40))?.algorithm, .sha1)
        XCTAssertEqual(Checksum("SHA256:" + String(repeating: "AB", count: 32))?.value, String(repeating: "ab", count: 32))
        XCTAssertEqual(Checksum(String(repeating: "a", count: 128))?.algorithm, .sha512)
        XCTAssertNil(Checksum(String(repeating: "a", count: 63)))
        XCTAssertNil(Checksum(String(repeating: "g", count: 64)))
    }

    func testReadsPastedLinks() {
        let sum = String(repeating: "c", count: 64)
        let links = NewLink.read("""
        Here: <https://example.com/a.dmg> \(sum)
        ftp://example.com/nope
        https://example.com/b.zip
        \(String(repeating: "d", count: 64))
        """)
        XCTAssertEqual(links.map(\.url.absoluteString), ["https://example.com/a.dmg", "https://example.com/b.zip"])
        XCTAssertEqual(links[0].checksum?.value, sum)
        XCTAssertNil(links[1].checksum, "a checksum on a line of its own belongs to no link")
    }

    func testSegmentsCoverTheFile() {
        let plan = Segment.plan(total: 10, count: 3)
        XCTAssertEqual(plan.map { [$0.start, $0.end] }, [[0, 2], [3, 5], [6, 9]])
        XCTAssertEqual(plan.reduce(0) { $0 + $1.length }, 10)
    }
}
