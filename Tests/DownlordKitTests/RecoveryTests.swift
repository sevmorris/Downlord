import CryptoKit
import XCTest
@testable import DownlordKit

/// Every test downloads from `tools/fake_server.py`, which fails in one particular way.
@MainActor
final class RecoveryTests: XCTestCase {
    private var root: URL!
    private var server: Process?
    private var port = 0

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("DownlordTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("out"), withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        server?.terminate()
        try? FileManager.default.removeItem(at: root)
    }

    private func startServer(size: Int = 2_000_000, faults: String = "{}", rate: Int = 0) throws {
        let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("tools/fake_server.py")
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["python3", script.path, "--size", "\(size)", "--faults", faults, "--rate", "\(rate)"]
        process.standardOutput = pipe
        try process.run()
        server = process
        let line = String(decoding: pipe.fileHandleForReading.availableData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        port = try XCTUnwrap(Int(line))
    }

    /// Four connections, as in the app, split the 2 MB file; pass 1 to test a single connection.
    private func makeQueue(connections: Int = 4) -> DownloadQueue {
        var settings = DownloadQueue.Settings(folder: root.appendingPathComponent("out"), stateFile: root.appendingPathComponent("queue.json"))
        settings.delay = { _ in 0.05 }
        settings.idleTimeout = 2
        settings.smallestSegment = 400_000
        let queue = DownloadQueue(settings: settings)
        queue.connectionsPerFile = connections
        return queue
    }

    private func file(_ number: Int, _ name: String = "report.bin", checksum: Checksum? = nil) -> NewLink {
        NewLink(url: URL(string: "http://localhost:\(port)/files/\(number)/\(name)")!, checksum: checksum)
    }

    private func wait(_ queue: DownloadQueue, seconds: Double = 30, until done: (DownloadQueue) -> Bool) async throws {
        let limit = Date().addingTimeInterval(seconds)
        while !done(queue) {
            if Date() > limit { return XCTFail("Timed out: \(queue.parts.map { "\($0.title) \($0.status) \($0.note ?? "")" })") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private struct Entry: Decodable { var file: Int?; var range: String?; var status: Int?; var sent: Int? }
    private func requests() async throws -> [Entry] {
        let (data, _) = try await URLSession.shared.data(from: URL(string: "http://localhost:\(port)/log")!)
        return try JSONDecoder().decode([Entry].self, from: data)
    }

    /// What the server would send in one clean go.
    private func original(_ number: Int, _ name: String = "report.bin") async throws -> Data {
        try await URLSession(configuration: .ephemeral).data(from: file(number, name).url).0
    }

    private func saved(_ part: Part) throws -> Data { try Data(contentsOf: URL(fileURLWithPath: try XCTUnwrap(part.finishedPath))) }

    // MARK: One connection

    func testResumesAfterDropsWithoutASecondFullDownload() async throws {
        try startServer(faults: #"{"0": {"drop_after": 500000, "drops": 3}}"#)
        let queue = makeQueue(connections: 1)
        queue.add([file(0)])
        try await wait(queue) { $0.parts[0].status == .done }
        let part = queue.parts[0]
        XCTAssertEqual(part.fullStarts, 1)
        XCTAssertEqual(part.resumes, 3)
        let seen = try await requests()
        XCTAssertEqual(seen.map(\.status), [200, 206, 206, 206])
        XCTAssertNil(seen[0].range)
        XCTAssertFalse(FileManager.default.fileExists(atPath: queue.partFile(for: part.id).path))
        XCTAssertEqual(part.fileName, "report.bin")
        let clean = try await original(0)
        XCTAssertEqual(try saved(part), clean)
    }

    /// macOS may throw away what it had received when a connection ends, so nothing here says how much was kept.
    func testFinishesWhenADropLosesWhatWasOnItsWay() async throws {
        try startServer(faults: #"{"0": {"drop_after": 500000, "drops": 3, "drop_at_once": true}}"#)
        let queue = makeQueue(connections: 1)
        queue.add([file(0)])
        try await wait(queue) { $0.parts[0].status == .done }
        let part = queue.parts[0]
        XCTAssertEqual(part.fullStarts + part.resumes, 4)
        let clean = try await original(0)
        XCTAssertEqual(try saved(part), clean)
    }

    func testResumesThroughARedirect() async throws {
        try startServer(faults: #"{"0": {"redirect": true, "drop_after": 500000, "drops": 2}}"#)
        let queue = makeQueue(connections: 1)
        queue.add([file(0)])
        try await wait(queue) { $0.parts[0].status == .done }
        let seen = try await requests()
        XCTAssertEqual(seen.map(\.range), [nil, "bytes=500000-", "bytes=1000000-"], "the last hop is asked for the rest")
        let clean = try await original(0)
        XCTAssertEqual(try saved(queue.parts[0]), clean)
    }

    func testRecoversFromASilentConnection() async throws {
        try startServer(faults: #"{"0": {"stall_after": 300000, "stalls": 1}}"#)
        let queue = makeQueue(connections: 1)
        queue.add([file(0)])
        try await wait(queue) { $0.parts[0].status == .done }
        XCTAssertEqual(queue.parts[0].fullStarts, 1)
        XCTAssertEqual(queue.parts[0].resumes, 1)
    }

    func testABusyServerIsAskedAgain() async throws {
        try startServer(faults: #"{"0": {"busy": 7}}"#)
        let queue = makeQueue(connections: 1)
        queue.add([file(0)])
        try await wait(queue) { $0.parts[0].status == .done }
        XCTAssertEqual(queue.parts[0].fullStarts, 1)
    }

    func testStopsStartingOverAtTheLimitUntilAsked() async throws {
        // Each start gets a little further, so only the number of starts can stop it.
        try startServer(faults: #"{"0": {"no_range": true, "drop_after": 100000, "drop_grows": 100000, "drops": 11}}"#)
        let queue = makeQueue(connections: 1)
        queue.add([file(0)])
        try await wait(queue) { $0.parts[0].status == .failed }
        XCTAssertEqual(queue.parts[0].fullStarts, DownloadQueue.automaticStarts)
        XCTAssertEqual(queue.parts[0].received, 1_000_000, "the bytes are kept")
        // The person may still spend one more at a time.
        queue.resume(queue.parts[0].id)
        try await wait(queue) { $0.parts[0].status == .failed }
        XCTAssertEqual(queue.parts[0].fullStarts, 11)
        queue.resume(queue.parts[0].id)
        try await wait(queue) { $0.parts[0].status == .done }
        XCTAssertEqual(queue.parts[0].fullStarts, 12)
        let clean = try await original(0)
        XCTAssertEqual(try saved(queue.parts[0]), clean)
    }

    func testStopsWhenTheServerNeverGetsAnyFurther() async throws {
        try startServer(faults: #"{"0": {"no_range": true, "drop_after": 500000, "drops": 99}}"#)
        let queue = makeQueue(connections: 1)
        queue.add([file(0)])
        try await wait(queue) { $0.parts[0].status == .failed }
        XCTAssertTrue(queue.parts[0].note?.contains("without sending anything new") == true)
        XCTAssertEqual(queue.parts[0].fullStarts, 6, "one start that brought something, and five that didn't")
        XCTAssertEqual(queue.parts[0].received, 500_000, "the bytes are kept")
    }

    func testDamagedArchiveIsCaught() async throws {
        try startServer(faults: #"{"0": {"damaged": true}}"#)
        let queue = makeQueue()
        queue.add([file(0, "bad.zip"), file(1, "good.zip")])
        try await wait(queue) { $0.parts.allSatisfy { $0.status == .done || $0.status == .failed } }
        XCTAssertEqual(queue.parts[0].status, .failed)
        XCTAssertTrue(queue.parts[0].note?.contains("damaged") == true)
        XCTAssertEqual(queue.parts[1].status, .done)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("out").path).sorted(),
                       ["Incomplete", "good.zip"])
    }

    func testCarriesOnAfterQuitting() async throws {
        try startServer(size: 4_000_000, rate: 4_000_000)
        var queue: DownloadQueue? = makeQueue(connections: 1)
        queue!.add([file(0)])
        try await wait(queue!) { $0.parts[0].received > 800_000 }
        queue!.pauseAll()
        try await wait(queue!) { $0.activeCount == 0 }
        queue = nil

        let next = makeQueue(connections: 1)
        XCTAssertGreaterThan(next.parts[0].received, 800_000)
        next.start()
        try await wait(next) { $0.parts[0].status == .done }
        XCTAssertEqual(next.parts[0].fullStarts, 1)
        XCTAssertEqual(next.parts[0].resumes, 1)
    }

    func testPauseThenResumeRightAway() async throws {
        try startServer(size: 4_000_000, rate: 8_000_000)
        let queue = makeQueue(connections: 1)
        queue.add([file(0)])
        try await wait(queue) { $0.parts[0].received > 500_000 }
        queue.pause(queue.parts[0].id)
        queue.resume(queue.parts[0].id)
        try await wait(queue) { $0.parts[0].status == .done }
        XCTAssertEqual(queue.parts[0].fullStarts, 1)
    }

    // MARK: The saved list

    func testOnlyYouCanReadTheSavedList() async throws {
        try startServer()
        let queue = makeQueue()
        queue.add([file(0)])
        try await wait(queue) { $0.parts[0].status == .done }
        let list = root.appendingPathComponent("queue.json")
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: list.path)[.posixPermissions] as? Int, 0o600)
    }

    /// 0.5 also saved Takeout parts, with fields and a status this version doesn't have.
    func testReadsAListFromTheVersionWithTakeout() async throws {
        try startServer()
        let incomplete = root.appendingPathComponent("out/Incomplete")
        try FileManager.default.createDirectory(at: incomplete, withIntermediateDirectories: true)
        let clean = try await original(0)
        try clean.prefix(700_000).write(to: incomplete.appendingPathComponent("file_A.part"))
        try Data(count: 5000).write(to: incomplete.appendingPathComponent("abc-1_0.part"))
        try Data("""
        [{"id": "abc-1#0", "job": "abc-1", "index": 0, "entryURL": "http://localhost:\(port)/nothing?j=abc-1&i=0", "nameConfirmed": false,
          "received": 5000, "fullStarts": 1, "resumes": 0, "status": "needsBrowser", "note": "Waiting for Google sign-in. Nothing is lost."},
         {"id": "file#A", "job": "file", "index": 0, "entryURL": "http://localhost:\(port)/files/0/report.bin", "fileName": "report.bin",
          "nameConfirmed": true, "total": 2000000, "received": 700000, "etag": "\\"file0\\"", "fullStarts": 1, "resumes": 0, "status": "downloading"},
         {"id": "file#B", "job": "file", "index": 1, "entryURL": "https://example.com/b", "nameConfirmed": false, "received": 9,
          "fullStarts": 1, "resumes": 0, "status": "done", "finishedPath": "/b"}]
        """.utf8).write(to: root.appendingPathComponent("queue.json"))

        let queue = makeQueue()
        guard queue.parts.count == 3 else { return XCTFail("read \(queue.parts.count) of 3 downloads") }
        XCTAssertEqual(queue.parts.map(\.status), [.waiting, .waiting, .done])
        XCTAssertEqual(queue.parts.map(\.received), [5000, 700_000, 9])
        queue.start()
        try await wait(queue) { $0.parts[0].status == .failed && $0.parts[1].status == .done }
        XCTAssertEqual(queue.parts[1].fullStarts, 1, "it carried on from 0.5's partial file")
        XCTAssertEqual(try saved(queue.parts[1]), clean)
        XCTAssertTrue(FileManager.default.fileExists(atPath: incomplete.appendingPathComponent("abc-1_0.part").path),
                      "a Takeout part's bytes stay until you remove it")
    }

    // MARK: Several connections, and what a server may send

    func testALinkSplitsBetweenConnections() async throws {
        try startServer(size: 4_000_000)
        let queue = makeQueue()
        XCTAssertEqual(queue.add([file(0)]), 1)
        try await wait(queue) { $0.parts[0].status == .done }
        let part = queue.parts[0]
        XCTAssertEqual(part.fileName, "report.bin", "named from the link, since the server gave no name")
        XCTAssertNil(part.segments, "a finished download keeps no segments")
        let seen = try await requests()
        let clean = try await original(0)
        XCTAssertEqual(try saved(part), clean)
        XCTAssertNil(seen[0].range, "the first request finds out the size")
        XCTAssertEqual(Set(seen.dropFirst().compactMap(\.range)),
                       ["bytes=0-999999", "bytes=1000000-1999999", "bytes=2000000-2999999", "bytes=3000000-3999999"])
        XCTAssertEqual(Set(seen.dropFirst().compactMap(\.status)), [206])
        XCTAssertFalse(FileManager.default.fileExists(atPath: queue.partFile(for: part.id).path))
    }

    func testSegmentsRecoverFromDrops() async throws {
        try startServer(size: 4_000_000, faults: #"{"0": {"drop_after": 300000, "drops": 3}}"#)
        let queue = makeQueue()
        queue.add([file(0)])
        try await wait(queue) { $0.parts[0].status == .done }
        let clean = try await original(0)
        XCTAssertEqual(try saved(queue.parts[0]), clean)
        XCTAssertGreaterThan(queue.parts[0].resumes, 0)
    }

    func testFallsBackToOneConnectionWhenRangesArePretend() async throws {
        try startServer(size: 2_000_000, faults: #"{"0": {"fake_ranges": true}}"#)
        let queue = makeQueue()
        queue.add([file(0)])
        try await wait(queue) { $0.parts[0].status == .done }
        let clean = try await original(0)
        XCTAssertEqual(try saved(queue.parts[0]), clean)
        let last = try await requests().last
        XCTAssertNil(last?.range, "the last request is one connection from zero")
        XCTAssertEqual(last?.sent, 2_000_000)
    }

    func testAServerThatCannotResumeStartsOverWithoutLosingBytes() async throws {
        try startServer(faults: #"{"0": {"no_range": true, "drop_after": 500000, "drops": 3}}"#)
        let queue = makeQueue()
        queue.add([file(0)])
        try await wait(queue) { $0.parts[0].status == .done }
        XCTAssertEqual(queue.parts[0].fullStarts, 4, "one for each drop, and the one that finished")
        XCTAssertNil(queue.parts[0].segments)
        let clean = try await original(0)
        XCTAssertEqual(try saved(queue.parts[0]), clean)
    }

    func testChecksums() async throws {
        try startServer(size: 1_000_000)
        let good = SHA256.hash(data: try await original(0)).map { String(format: "%02x", $0) }.joined()
        let queue = makeQueue()
        queue.add([file(0, "a.bin", checksum: Checksum(good)), file(1, "b.bin", checksum: Checksum(String(repeating: "0", count: 64)))])
        try await wait(queue) { $0.parts.allSatisfy { $0.status == .done || $0.status == .failed } }
        XCTAssertEqual(queue.parts[0].status, .done)
        XCTAssertEqual(queue.parts[0].note, "SHA-256 matches.")
        XCTAssertEqual(queue.parts[1].status, .failed)
        XCTAssertTrue(queue.parts[1].note?.contains("doesn't match") == true)
        XCTAssertNil(queue.parts[1].finishedPath, "a file that fails its checksum is not filed as finished")
    }

    func testAWebPageIsNeverSavedAndDoesNotBlockTheRest() async throws {
        try startServer(faults: #"{"0": {"page": true}, "1": {"sign_in": true}}"#)
        let queue = makeQueue()
        queue.add([file(0), file(1), file(2)])
        try await wait(queue) { $0.parts.allSatisfy { $0.status == .done || $0.status == .failed } }
        XCTAssertEqual(queue.parts.map(\.status), [.failed, .failed, .done])
        XCTAssertEqual(queue.parts.map(\.note), [DownloadQueue.pageInstead, DownloadQueue.signInFirst, nil])
        XCTAssertEqual(queue.parts.map(\.received), [0, 0, 2_000_000])
    }

    func testTheServersNameWinsAndSameNamesDontCollide() async throws {
        try startServer(faults: #"{"1": {"disposition": "Real Name.bin"}}"#)
        let queue = makeQueue(connections: 1)
        queue.add([file(0, "x.bin"), file(1, "y.bin"), file(2, "x.bin")])
        try await wait(queue) { $0.parts.allSatisfy { $0.status == .done } }
        let names = queue.parts.compactMap(\.finishedPath).map { URL(fileURLWithPath: $0).lastPathComponent }
        XCTAssertEqual(Set(names), ["x.bin", "Real Name.bin", "x 2.bin"])
    }

    func testTheSameLinkIsNotAddedTwiceWhileWaiting() async throws {
        try startServer()
        let queue = makeQueue()
        queue.pauseAll()
        XCTAssertEqual(queue.add([file(0), file(0)]), 1)
        XCTAssertEqual(queue.add([file(0)]), 0)
    }

    func testSegmentsCarryOnAfterQuitting() async throws {
        try startServer(size: 4_000_000, rate: 250_000)
        var queue: DownloadQueue? = makeQueue()
        queue!.add([file(0)])
        try await wait(queue!) { $0.parts[0].received > 500_000 }
        queue!.pauseAll()
        try await wait(queue!) { $0.activeCount == 0 }
        let had = queue!.parts[0].received
        queue = nil

        let next = makeQueue()
        XCTAssertEqual(next.parts[0].segments?.count, 4)
        XCTAssertEqual(next.parts[0].received, had)
        next.start()
        try await wait(next) { $0.parts[0].status == .done }
        let clean = try await original(0)
        XCTAssertEqual(try saved(next.parts[0]), clean)
        let starts = try await requests().compactMap(\.range).compactMap { Int($0.dropFirst(6).prefix { $0 != "-" }) }
        XCTAssertTrue(starts.contains { $0 % 1_000_000 != 0 }, "some segment carried on from the middle: \(starts)")
    }
}
