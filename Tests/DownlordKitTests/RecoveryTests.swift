import CryptoKit
import XCTest
@testable import DownlordKit

/// Every test downloads from `tools/fake_takeout.py`, which fails in one particular way.
/// Takeout parts come from its fake Takeout; plain downloads from its `/files/<n>/<name>`.
@MainActor
final class RecoveryTests: XCTestCase {
    private var root: URL!
    private var server: Process?
    private var port = 0

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("DownlordTests-\(UUID().uuidString)")
        for folder in ["out", "browser"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
    }

    override func tearDown() async throws {
        server?.terminate()
        try? FileManager.default.removeItem(at: root)
    }

    private func startServer(parts: Int = 1, size: Int = 2_000_000, faults: String = "{}", rate: Int = 0) throws {
        let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("tools/fake_takeout.py")
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["python3", script.path, "--parts", "\(parts)", "--size", "\(size)", "--faults", faults,
                             "--rate", "\(rate)", "--signed-in"]
        process.standardOutput = pipe
        try process.run()
        server = process
        let line = String(decoding: pipe.fileHandleForReading.availableData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        port = try XCTUnwrap(Int(line))
    }

    private func makeQueue() -> DownloadQueue {
        var settings = DownloadQueue.Settings(folder: root.appendingPathComponent("out"), browserFolder: root.appendingPathComponent("browser"),
                                              stateFile: root.appendingPathComponent("queue.json"), hosts: .local(port: port))
        settings.delay = { _ in 0.05 }
        settings.idleTimeout = 2
        settings.smallestSegment = 400_000
        let queue = DownloadQueue(settings: settings)
        queue.cookies = { [HTTPCookie(properties: [.name: "sid", .value: "test", .domain: "localhost", .path: "/"])!] }
        return queue
    }

    private func link(_ index: Int) -> TakeoutLink {
        TakeoutLink(URL(string: "http://localhost:\(port)/takeout/download?j=job&i=\(index)&user=1")!, hosts: .local(port: port))!
    }

    private func wait(_ queue: DownloadQueue, seconds: Double = 30, until done: (DownloadQueue) -> Bool) async throws {
        let limit = Date().addingTimeInterval(seconds)
        while !done(queue) {
            if Date() > limit { return XCTFail("Timed out: \(queue.parts.map { "\($0.title) \($0.status) \($0.note ?? "")" })") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private struct Entry: Decodable { var part: Int?; var file: Int?; var range: String?; var status: Int?; var sent: Int? }
    private func requests() async throws -> [Entry] {
        let (data, _) = try await URLSession.shared.data(from: URL(string: "http://localhost:\(port)/log")!)
        return try JSONDecoder().decode([Entry].self, from: data)
    }

    /// What the server would send in one clean go.
    private func original(_ index: Int) async throws -> Data {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpAdditionalHeaders = ["Cookie": "sid=test"]
        configuration.httpShouldSetCookies = false
        return try await URLSession(configuration: configuration).data(from: link(index).url).0
    }

    private func saved(_ part: Part) throws -> Data { try Data(contentsOf: URL(fileURLWithPath: try XCTUnwrap(part.finishedPath))) }

    func testResumesAfterDropsWithoutASecondFullDownload() async throws {
        try startServer(faults: #"{"0": {"drop_after": 500000, "drops": 3}}"#)
        let queue = makeQueue()
        queue.add([link(0)])
        try await wait(queue) { $0.parts[0].status == .done }
        let part = queue.parts[0]
        XCTAssertEqual(part.fullStarts, 1)
        XCTAssertEqual(part.resumes, 3)
        let seen = try await requests()
        XCTAssertEqual(seen.map(\.status), [200, 206, 206, 206])
        XCTAssertNil(seen[0].range)
        XCTAssertFalse(FileManager.default.fileExists(atPath: queue.partFile(for: part.id).path))
        XCTAssertEqual(part.fileName, "takeout-20260101T000000Z-1-001.zip")
        let clean = try await original(0)
        XCTAssertEqual(try saved(part), clean)
    }

    func testRecoversFromASilentConnection() async throws {
        try startServer(faults: #"{"0": {"stall_after": 300000, "stalls": 1}}"#)
        let queue = makeQueue()
        queue.add([link(0)])
        try await wait(queue) { $0.parts[0].status == .done }
        XCTAssertEqual(queue.parts[0].fullStarts, 1)
        XCTAssertEqual(queue.parts[0].resumes, 1)
    }

    func testBusyServerCostsNoDownloads() async throws {
        try startServer(faults: #"{"0": {"busy": 7}}"#)
        let queue = makeQueue()
        queue.add([link(0)])
        try await wait(queue) { $0.parts[0].status == .done }
        XCTAssertEqual(queue.parts[0].fullStarts, 1)
    }

    func testStopsBeforeUsingUpGooglesLimitWhenResumeIsIgnored() async throws {
        try startServer(faults: #"{"0": {"no_range": true, "drop_after": 500000, "drops": 4}}"#)
        let queue = makeQueue()
        queue.add([link(0)])
        try await wait(queue) { $0.parts[0].status == .failed }
        XCTAssertEqual(queue.parts[0].fullStarts, DownloadQueue.automaticStarts)
        XCTAssertEqual(queue.parts[0].received, 500_000, "the bytes are kept")
        // The person may still spend one more at a time.
        queue.resume(queue.parts[0].id)
        try await wait(queue) { $0.parts[0].status == .failed }
        XCTAssertEqual(queue.parts[0].fullStarts, 4)
        queue.resume(queue.parts[0].id)
        try await wait(queue) { $0.parts[0].status == .done }
        XCTAssertEqual(queue.parts[0].fullStarts, 5)
        let clean = try await original(0)
        XCTAssertEqual(try saved(queue.parts[0]), clean)
    }

    func testExpiredSessionPausesTheQueueThenContinues() async throws {
        try startServer(parts: 3, faults: #"{"1": {"expire_after": 700000, "expiries": 1}}"#, rate: 20_000_000)
        let queue = makeQueue()
        queue.maxActive = 1
        queue.add([link(0), link(1), link(2)])
        try await wait(queue) { $0.signInPart != nil }
        XCTAssertEqual(queue.parts[1].status, .needsBrowser)
        XCTAssertEqual(queue.parts[1].received, 700_000)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(queue.parts[2].status, .waiting, "nothing new starts while signed out")

        // Sign in the way the browser window does: follow the link and stop at the file.
        let jar = URLSessionConfiguration.ephemeral
        let session = URLSession(configuration: jar)
        let target = queue.parts[1].entryURL.absoluteString.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
        let catcher = RedirectCatcher(hosts: .local(port: port))
        _ = try? await session.data(from: URL(string: "http://localhost:\(port)/finish?continue=\(target)")!, delegate: catcher)
        let fresh = jar.httpCookieStorage?.cookies ?? []
        queue.cookies = { fresh }
        queue.capture(try XCTUnwrap(catcher.caught), clicked: nil)

        try await wait(queue) { $0.parts.allSatisfy { $0.status == .done } }
        XCTAssertEqual(queue.parts.map(\.fullStarts), [1, 1, 1])
        XCTAssertEqual(queue.parts[1].resumes, 1)
    }

    func testAWebPageIsNeverSavedAsAnArchiveAndDoesNotBlockTheRest() async throws {
        try startServer(parts: 2, faults: #"{"0": {"page": true}}"#)
        let queue = makeQueue()
        queue.add([link(0), link(1)])
        try await wait(queue) { $0.signInPart != nil }
        queue.browserShowedPage()
        try await wait(queue) { $0.parts[1].status == .done }
        XCTAssertEqual(queue.parts[0].status, .failed)
        XCTAssertEqual(queue.parts[0].received, 0)
    }

    func testAFreshLinkThatLeadsToAPageStopsAtOnce() async throws {
        try startServer(faults: #"{"0": {"page": true}}"#)
        let queue = makeQueue()
        queue.add([link(0)])
        try await wait(queue) { $0.signInPart != nil }
        let catcher = RedirectCatcher(hosts: .local(port: port))
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage?.setCookie(await queue.cookies()[0])
        _ = try? await URLSession(configuration: configuration).data(from: link(0).url, delegate: catcher)
        queue.capture(try XCTUnwrap(catcher.caught), clicked: nil)
        try await wait(queue) { $0.parts[0].status == .failed }
        XCTAssertEqual(queue.parts[0].note, DownloadQueue.pageInstead)
        let seen = try await requests()
        XCTAssertEqual(seen.count, 2)
    }

    func testDamagedArchiveIsCaught() async throws {
        try startServer(faults: #"{"0": {"damaged": true}}"#)
        let queue = makeQueue()
        queue.add([link(0)])
        try await wait(queue) { $0.parts[0].status == .failed }
        XCTAssertTrue(queue.parts[0].note?.contains("damaged") == true)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("out").path), ["Incomplete"])
    }

    func testPicksUpBigLouiesPartialAndSkipsItsFinishedFiles() async throws {
        try startServer(parts: 3)
        let browser = root.appendingPathComponent("browser")
        let second = try await original(1), third = try await original(2)
        let partial = browser.appendingPathComponent("takeout-20260101T000000Z-1-002.duckload")
        try second.prefix(1_200_000).write(to: partial)
        try Data().write(to: browser.appendingPathComponent("takeout-20260101T000000Z-1-002.zip"))
        try third.write(to: browser.appendingPathComponent("takeout-20260101T000000Z-1-003.zip"))
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3600)], ofItemAtPath: partial.path)
        let before = try await requests().count

        let queue = makeQueue()
        queue.add([link(0), link(1), link(2)])
        try await wait(queue) { $0.parts.allSatisfy { $0.status == .done } }
        let seen = try await requests().dropFirst(before)
        XCTAssertEqual(seen.compactMap(\.part).sorted(), [0, 1], "part 3 needed no request")
        XCTAssertEqual(seen.first { $0.part == 1 }?.range, "bytes=1200000-")
        XCTAssertEqual(queue.parts[1].fullStarts, 0)
        XCTAssertEqual(try saved(queue.parts[1]), second)
        XCTAssertEqual(try Data(contentsOf: partial).count, 1_200_000, "the browser's file is untouched")
    }

    func testSkipsPartsFiledInAnotherFolder() async throws {
        try startServer(parts: 2)
        let filed = root.appendingPathComponent("filed")
        try FileManager.default.createDirectory(at: filed, withIntermediateDirectories: true)
        try await original(1).write(to: filed.appendingPathComponent("takeout-20260101T000000Z-1-002.zip"))
        let before = try await requests().count
        let queue = makeQueue()
        queue.settings.ownedFolders = [filed]
        queue.add([link(0), link(1)])
        try await wait(queue) { $0.parts.allSatisfy { $0.status == .done } }
        let seen = try await requests().dropFirst(before)
        XCTAssertEqual(seen.map(\.part), [0])
    }

    func testLeavesAPartialAloneWhileTheBrowserIsWritingIt() async throws {
        try startServer(parts: 1)
        let data = try await original(0)
        try data.prefix(900_000).write(to: root.appendingPathComponent("browser/takeout-20260101T000000Z-1-001.duckload"))
        let queue = makeQueue()
        queue.add([link(0)])
        try await wait(queue) { $0.parts[0].status == .done }
        XCTAssertEqual(queue.parts[0].fullStarts, 1)
        XCTAssertEqual(queue.parts[0].resumes, 0)
    }

    func testCarriesOnAfterQuitting() async throws {
        try startServer(size: 4_000_000, rate: 4_000_000)
        var queue: DownloadQueue? = makeQueue()
        queue!.add([link(0)])
        try await wait(queue!) { $0.parts[0].received > 800_000 }
        queue!.pauseAll()
        try await wait(queue!) { $0.activeCount == 0 }
        queue = nil

        let next = makeQueue()
        XCTAssertGreaterThan(next.parts[0].received, 800_000)
        next.start()
        try await wait(next) { $0.parts[0].status == .done }
        XCTAssertEqual(next.parts[0].fullStarts, 1)
        XCTAssertEqual(next.parts[0].resumes, 1)
    }

    func testPauseThenResumeRightAway() async throws {
        try startServer(size: 4_000_000, rate: 8_000_000)
        let queue = makeQueue()
        queue.add([link(0)])
        try await wait(queue) { $0.parts[0].received > 500_000 }
        queue.pause(queue.parts[0].id)
        queue.resume(queue.parts[0].id)
        try await wait(queue) { $0.parts[0].status == .done }
        XCTAssertEqual(queue.parts[0].fullStarts, 1)
    }

    func testSavedListHoldsNoSecrets() async throws {
        try startServer()
        let queue = makeQueue()
        let url = URL(string: link(0).url.absoluteString + "&rapt=TOPSECRET")!
        queue.add([TakeoutLink(url, hosts: .local(port: port))!])
        try await wait(queue) { $0.parts[0].status == .done }
        let file = root.appendingPathComponent("queue.json")
        let text = try String(contentsOf: file, encoding: .utf8)
        XCTAssertFalse(text.contains("TOPSECRET"))
        XCTAssertFalse(text.contains("sid"))
        XCTAssertFalse(text.contains("&t="))
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int, 0o600)
    }

    // MARK: Plain downloads

    private func file(_ number: Int, _ name: String = "report.bin", checksum: Checksum? = nil) -> NewLink {
        NewLink(url: URL(string: "http://localhost:\(port)/files/\(number)/\(name)")!, checksum: checksum)
    }

    private func plainOriginal(_ number: Int) async throws -> Data {
        try await URLSession(configuration: .ephemeral).data(from: file(number).url).0
    }

    func testAPlainLinkSplitsBetweenConnections() async throws {
        try startServer(size: 4_000_000)
        let queue = makeQueue()
        queue.connectionsPerFile = 4
        XCTAssertEqual(queue.add([file(0)]), 1)
        try await wait(queue) { $0.parts[0].status == .done }
        let part = queue.parts[0]
        XCTAssertFalse(part.isTakeout)
        XCTAssertEqual(part.fileName, "report.bin", "named from the link, since the server gave no name")
        XCTAssertNil(part.segments, "a finished download keeps no segments")
        let seen = try await requests()
        let clean = try await plainOriginal(0)
        XCTAssertEqual(try saved(part), clean)
        XCTAssertNil(seen[0].range, "the first request finds out the size")
        XCTAssertEqual(Set(seen.dropFirst().compactMap(\.range)),
                       ["bytes=0-999999", "bytes=1000000-1999999", "bytes=2000000-2999999", "bytes=3000000-3999999"])
        XCTAssertEqual(Set(seen.dropFirst().compactMap(\.status)), [206])
        XCTAssertFalse(FileManager.default.fileExists(atPath: queue.partFile(for: part.id).path))
    }

    func testSegmentsRecoverFromDrops() async throws {
        try startServer(size: 4_000_000, faults: #"{"f0": {"drop_after": 300000, "drops": 3}}"#)
        let queue = makeQueue()
        queue.add([file(0)])
        try await wait(queue) { $0.parts[0].status == .done }
        let clean = try await plainOriginal(0)
        XCTAssertEqual(try saved(queue.parts[0]), clean)
        XCTAssertGreaterThan(queue.parts[0].resumes, 0)
    }

    func testFallsBackToOneConnectionWhenRangesArePretend() async throws {
        try startServer(size: 2_000_000, faults: #"{"f0": {"fake_ranges": true}}"#)
        let queue = makeQueue()
        queue.add([file(0)])
        try await wait(queue) { $0.parts[0].status == .done }
        let clean = try await plainOriginal(0)
        XCTAssertEqual(try saved(queue.parts[0]), clean)
        let last = try await requests().last
        XCTAssertNil(last?.range, "the last request is one connection from zero")
        XCTAssertEqual(last?.sent, 2_000_000)
    }

    func testAServerThatCannotResumeStartsOverWithoutLosingBytes() async throws {
        try startServer(faults: #"{"f0": {"no_range": true, "drop_after": 500000, "drops": 3}}"#)
        let queue = makeQueue()
        queue.add([file(0)])
        try await wait(queue) { $0.parts[0].status == .done }
        XCTAssertEqual(queue.parts[0].fullStarts, 4, "more than Google's three, since this isn't Google")
        XCTAssertNil(queue.parts[0].segments)
        let clean = try await plainOriginal(0)
        XCTAssertEqual(try saved(queue.parts[0]), clean)
    }

    func testChecksums() async throws {
        try startServer(size: 1_000_000)
        let good = SHA256.hash(data: try await plainOriginal(0)).map { String(format: "%02x", $0) }.joined()
        let queue = makeQueue()
        queue.add([file(0, "a.bin", checksum: Checksum(good)), file(1, "b.bin", checksum: Checksum(String(repeating: "0", count: 64)))])
        try await wait(queue) { $0.parts.allSatisfy { $0.status == .done || $0.status == .failed } }
        XCTAssertEqual(queue.parts[0].status, .done)
        XCTAssertEqual(queue.parts[0].note, "SHA-256 matches.")
        XCTAssertEqual(queue.parts[1].status, .failed)
        XCTAssertTrue(queue.parts[1].note?.contains("doesn't match") == true)
        XCTAssertNil(queue.parts[1].finishedPath, "a file that fails its checksum is not filed as finished")
    }

    func testAPlainWebPageFailsWithoutTheBrowserWindow() async throws {
        try startServer(faults: #"{"f0": {"page": true}}"#)
        let queue = makeQueue()
        queue.add([file(0), file(1)])
        try await wait(queue) { $0.parts.allSatisfy { $0.status == .done || $0.status == .failed } }
        XCTAssertEqual(queue.parts[0].status, .failed)
        XCTAssertEqual(queue.parts[0].note, DownloadQueue.plainPage)
        XCTAssertEqual(queue.parts[1].status, .done)
        XCTAssertNil(queue.signInPart)
    }

    func testTheServersNameWinsAndSameNamesDontCollide() async throws {
        try startServer(faults: #"{"f1": {"disposition": "Real Name.bin"}}"#)
        let queue = makeQueue()
        queue.connectionsPerFile = 1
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
        let clean = try await plainOriginal(0)
        XCTAssertEqual(try saved(next.parts[0]), clean)
        let starts = try await requests().compactMap(\.range).compactMap { Int($0.dropFirst(6).prefix { $0 != "-" }) }
        XCTAssertTrue(starts.contains { $0 % 1_000_000 != 0 }, "some segment carried on from the middle: \(starts)")
    }
}

private final class RedirectCatcher: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let hosts: HostPolicy
    var caught: URL?
    init(hosts: HostPolicy) { self.hosts = hosts }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        guard let url = request.url, hosts.isDirectDownload(url) else { return request }
        caught = url
        return nil
    }
}
