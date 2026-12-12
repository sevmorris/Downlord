import DoggyBagKit
import SwiftUI

/// The one place the version is written; build.sh and release.sh read it for the Info.plist.
let appVersion = "0.1"

@main
struct DoggyBagApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        Window("Doggy Bag", id: "main") {
            ContentView(model: delegate.model, queue: delegate.model.queue, browser: delegate.model.browser)
                .frame(minWidth: 900, minHeight: 520)
        }
        .defaultSize(width: 1240, height: 780)
        .commands { CommandGroup(replacing: .newItem) {} }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()

    func applicationDidFinishLaunching(_ notification: Notification) {
        model.start()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationWillTerminate(_ notification: Notification) {
        model.queue.save()
    }
}

@MainActor
final class AppModel: ObservableObject {
    let queue: DownloadQueue
    let browser: Browser

    @Published var ownedFolders: [URL] {
        didSet {
            queue.settings.ownedFolders = ownedFolders
            defaults.set(ownedFolders.map(\.path), forKey: "ownedFolders")
        }
    }
    @Published private(set) var folder: URL
    private let defaults: UserDefaults

    init() {
        let files = FileManager.default
        let downloads = files.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        let support = files.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Doggy Bag")
        var settings = DownloadQueue.Settings(folder: downloads.appendingPathComponent("Takeout"), browserFolder: downloads,
                                              stateFile: support.appendingPathComponent("queue.json"))
        var defaults = UserDefaults.standard
        var isFake = false
        #if DEBUG
        // Points the whole app at tools/fake_takeout.py, with its own folders, list and sign-in.
        let environment = ProcessInfo.processInfo.environment
        if let port = environment["DOGGYBAG_FAKE_PORT"].flatMap(Int.init), let root = environment["DOGGYBAG_FAKE_ROOT"] {
            let root = URL(fileURLWithPath: root)
            settings = .init(folder: root.appendingPathComponent("Takeout"), browserFolder: root.appendingPathComponent("browser"),
                             stateFile: root.appendingPathComponent("queue.json"), hosts: .local(port: port))
            settings.idleTimeout = 5
            defaults = UserDefaults(suiteName: "DoggyBagFake")!
            isFake = true
        }
        #endif
        if !isFake, let saved = defaults.string(forKey: "folder") { settings.folder = URL(fileURLWithPath: saved) }
        let owned = (defaults.stringArray(forKey: "ownedFolders") ?? []).map { URL(fileURLWithPath: $0) }
        settings.ownedFolders = owned

        self.defaults = defaults
        folder = settings.folder
        ownedFolders = owned
        queue = DownloadQueue(settings: settings)
        let saved = defaults.integer(forKey: "maxActive")
        queue.maxActive = saved == 0 ? 3 : min(6, saved)
        browser = Browser(queue: queue, privately: isFake)
    }

    func start() {
        let browser = browser
        queue.cookies = { await browser.cookies() }
        Task {
            queue.userAgent = await browser.userAgent()
            browser.goHome()
            queue.start()
        }
    }

    func setMaxActive(_ count: Int) {
        queue.maxActive = count
        defaults.set(count, forKey: "maxActive")
    }

    /// Only while nothing is unfinished, because partial files live inside the folder.
    var canMoveFolder: Bool { queue.parts.allSatisfy { $0.status == .done } }

    func chooseFolder() {
        guard let url = pick("Save finished parts here", prompt: "Choose") else { return }
        queue.settings.folder = url
        folder = url
        defaults.set(url.path, forKey: "folder")
    }

    func addOwnedFolder() {
        guard let url = pick("Choose a folder where you keep finished Takeout files. Doggy Bag only reads it.", prompt: "Look Here") else { return }
        if !ownedFolders.contains(url) { ownedFolders.append(url) }
    }

    private func pick(_ message: String, prompt: String) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.message = message
        panel.prompt = prompt
        return panel.runModal() == .OK ? panel.url : nil
    }
}
