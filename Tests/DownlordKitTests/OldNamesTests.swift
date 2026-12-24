import XCTest
@testable import DownlordKit

/// The move from Dernlerd and Doggy Bag, against folders and defaults in a scratch folder, never the real ones.
final class OldNamesTests: XCTestCase {
    private var root: URL!
    private var defaults: UserDefaults!
    private var state: URL { root.appendingPathComponent("Support/Downlord/queue.json") }
    private var downloads: URL { root.appendingPathComponent("Downloads") }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("OldNamesTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        // Named by a path, so nothing lands in ~/Library/Preferences.
        defaults = UserDefaults(suiteName: root.appendingPathComponent("defaults").path)
    }

    override func tearDownWithError() throws {
        defaults.removePersistentDomain(forName: root.appendingPathComponent("defaults").path)
        try? FileManager.default.removeItem(at: root)
    }

    private func oldList(_ support: String, _ text: String) throws {
        let folder = root.appendingPathComponent("Support/\(support)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: folder.appendingPathComponent("queue.json"))
    }

    private func move(_ domains: [String: [String: Any]]) {
        OldNames.move(to: state, defaults: defaults, downloads: downloads, domain: { domains[$0] })
    }

    func testDernlerdsListAndSettingsComeAcross() throws {
        try oldList("Dernlerd", "dernlerd")
        try oldList("Doggy Bag", "doggy")
        move(["io.github.sevmorris.Dernlerd": ["maxActive": 5, "connectionsPerFile": 2, "movedFromDoggyBag": true],
              "io.github.sevmorris.DoggyBag": ["maxActive": 1, "folder": "/doggy"]])
        XCTAssertEqual(try String(contentsOf: state, encoding: .utf8), "dernlerd")
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("Support/Dernlerd").path))
        XCTAssertEqual(defaults.integer(forKey: "maxActive"), 5)
        XCTAssertEqual(defaults.integer(forKey: "connectionsPerFile"), 2)
        // Dernlerd saved no folder, so its default is kept, where its unfinished files are.
        XCTAssertEqual(defaults.string(forKey: "folder"), downloads.appendingPathComponent("Dernlerd").path)
        XCTAssertNil(defaults.object(forKey: "movedFromDoggyBag"))
    }

    func testAFolderDernlerdSavedWins() throws {
        try oldList("Dernlerd", "dernlerd")
        move(["io.github.sevmorris.Dernlerd": ["folder": "/chosen", "ownedFolders": ["/a"]]])
        XCTAssertEqual(defaults.string(forKey: "folder"), "/chosen")
        XCTAssertNil(defaults.object(forKey: "ownedFolders"), "it only served Takeout")
    }

    func testDoggyBagWhenDernlerdNeverRan() throws {
        try oldList("Doggy Bag", "doggy")
        move(["io.github.sevmorris.DoggyBag": ["maxActive": 2]])
        XCTAssertEqual(try String(contentsOf: state, encoding: .utf8), "doggy")
        XCTAssertEqual(defaults.integer(forKey: "maxActive"), 2)
        XCTAssertEqual(defaults.string(forKey: "folder"), downloads.appendingPathComponent("Takeout").path)
    }

    func testDernlerdsSettingsWithoutAListLeaveTheFolderAlone() {
        move(["io.github.sevmorris.Dernlerd": ["maxActive": 4]])
        XCTAssertEqual(defaults.integer(forKey: "maxActive"), 4)
        XCTAssertNil(defaults.string(forKey: "folder"))
    }

    func testItMovesOnceAndNeverOverAList() throws {
        try FileManager.default.createDirectory(at: state.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("mine".utf8).write(to: state)
        try oldList("Dernlerd", "dernlerd")
        move(["io.github.sevmorris.Dernlerd": ["maxActive": 5]])
        XCTAssertEqual(try String(contentsOf: state, encoding: .utf8), "mine")
        defaults.removeObject(forKey: "maxActive")
        move(["io.github.sevmorris.Dernlerd": ["maxActive": 6]])
        XCTAssertEqual(defaults.integer(forKey: "maxActive"), 0, "a second launch moves nothing")
    }

    func testNothingOld() {
        move([:])
        XCTAssertNil(defaults.string(forKey: "folder"))
        XCTAssertTrue(defaults.bool(forKey: "movedFromOldNames"))
    }
}
