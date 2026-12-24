import XCTest
@testable import DownlordKit

final class LinkTests: XCTestCase {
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
