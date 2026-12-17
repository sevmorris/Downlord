import Combine
import DernlerdKit
import SwiftUI

/// The one place the version is written; build.sh and release.sh read it for the Info.plist.
let appVersion = "0.2"

@main
struct DernlerdApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        Window("Dernlerd", id: "main") {
            ContentView(model: delegate.model, queue: delegate.model.queue, browser: delegate.model.browser)
        }
        .defaultSize(width: 680, height: 600)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Add Links…") { delegate.model.isAddingLinks = true }.keyboardShortcut("n")
            }
            CommandGroup(after: .pasteboard) {
                Button("Add Links from Clipboard") { delegate.model.addFromClipboard() }.keyboardShortcut("v", modifiers: [.command, .shift])
            }
            CommandGroup(before: .windowList) {
                MainWindowButton()
                Button("Google Takeout") { delegate.model.showTakeout() }.keyboardShortcut("t", modifiers: [.command, .shift])
                Divider()
            }
        }
    }
}

/// Brings back the list after its window was closed. With the Takeout window open, the Dock icon won't.
private struct MainWindowButton: View {
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Button("Dernlerd") { openWindow(id: "main") }.keyboardShortcut("0")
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
    @Published var isAddingLinks = false
    @Published var message: String?
    private let defaults: UserDefaults
    private var takeoutWindow: NSWindow?
    private var watches: Set<AnyCancellable> = []

    init() {
        let files = FileManager.default
        let downloads = files.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        let support = files.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Dernlerd")
        var settings = DownloadQueue.Settings(folder: downloads.appendingPathComponent("Dernlerd"), browserFolder: downloads,
                                              stateFile: support.appendingPathComponent("queue.json"))
        var defaults = UserDefaults.standard
        var isFake = false
        #if DEBUG
        // Points the whole app at tools/fake_takeout.py, with its own folders, list and sign-in.
        let environment = ProcessInfo.processInfo.environment
        if let port = environment["DERNLERD_FAKE_PORT"].flatMap(Int.init), let root = environment["DERNLERD_FAKE_ROOT"] {
            let root = URL(fileURLWithPath: root)
            settings = .init(folder: root.appendingPathComponent("Downloads"), browserFolder: root.appendingPathComponent("browser"),
                             stateFile: root.appendingPathComponent("queue.json"), hosts: .local(port: port))
            settings.idleTimeout = 5
            settings.smallestSegment = 256 << 10
            defaults = UserDefaults(suiteName: "DernlerdFake")!
            isFake = true
        }
        #endif
        if !isFake { Self.moveFromDoggyBag(to: settings.stateFile, defaults: defaults, downloads: downloads) }
        if let saved = defaults.string(forKey: "folder"), !isFake { settings.folder = URL(fileURLWithPath: saved) }
        let owned = (defaults.stringArray(forKey: "ownedFolders") ?? []).map { URL(fileURLWithPath: $0) }
        settings.ownedFolders = owned

        self.defaults = defaults
        folder = settings.folder
        ownedFolders = owned
        queue = DownloadQueue(settings: settings)
        let saved = defaults.integer(forKey: "maxActive")
        queue.maxActive = saved == 0 ? 3 : min(6, saved)
        let connections = defaults.integer(forKey: "connectionsPerFile")
        queue.connectionsPerFile = connections == 0 ? 4 : min(8, connections)
        browser = Browser(queue: queue, privately: isFake)
    }

    /// Doggy Bag was this app's name until 0.2. Its list, and the settings that point at folders, come along once.
    /// Its sign-in stays behind, in WebKit storage that belongs to the old name.
    private static func moveFromDoggyBag(to stateFile: URL, defaults: UserDefaults, downloads: URL) {
        guard !defaults.bool(forKey: "movedFromDoggyBag") else { return }
        defaults.set(true, forKey: "movedFromDoggyBag")
        let files = FileManager.default
        let oldFolder = stateFile.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Doggy Bag")
        let oldState = oldFolder.appendingPathComponent("queue.json")
        var movedList = false
        if files.fileExists(atPath: oldState.path), !files.fileExists(atPath: stateFile.path) {
            try? files.createDirectory(at: stateFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            movedList = (try? files.moveItem(at: oldState, to: stateFile)) != nil
            if (try? files.contentsOfDirectory(atPath: oldFolder.path))?.isEmpty == true { try? files.removeItem(at: oldFolder) }
        }
        guard let old = UserDefaults(suiteName: "io.github.sevmorris.DoggyBag") else { return }
        for key in ["folder", "ownedFolders", "maxActive"] where defaults.object(forKey: key) == nil {
            if let value = old.object(forKey: key) { defaults.set(value, forKey: key) }
        }
        // Doggy Bag kept unfinished parts in Downloads/Takeout/Incomplete. Stay there so they are found.
        if movedList, defaults.string(forKey: "folder") == nil {
            defaults.set(downloads.appendingPathComponent("Takeout").path, forKey: "folder")
        }
    }

    func start() {
        let browser = browser
        queue.cookies = { await browser.cookies() }
        // Google wants a password, or a fresh link: that happens in the Takeout window, whichever windows are open.
        // This runs before the browser starts loading, so the page loads into a window.
        queue.$signInPart.removeDuplicates().sink { [weak self] part in
            if part != nil { self?.showTakeout() }
        }.store(in: &watches)
        Task {
            queue.userAgent = await browser.userAgent()
            queue.start()
        }
    }

    // MARK: The Takeout window

    /// An AppKit window that only hides when closed. A SwiftUI window scene takes the web view out of its window on
    /// close and puts it back on reopen, after which WebKit draws nothing until the next page loads.
    func showTakeout() {
        if takeoutWindow == nil {
            let hosting = NSHostingController(rootView: TakeoutView(model: self, queue: queue, browser: browser))
            hosting.sceneBridgingOptions = [.toolbars]
            let window = NSWindow(contentViewController: hosting)
            window.title = "Google Takeout"
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            window.isReleasedWhenClosed = false
            // The Window menu has its own Google Takeout item, which works while the window is hidden too.
            window.isExcludedFromWindowsMenu = true
            window.tabbingMode = .disallowed
            window.setContentSize(NSSize(width: 1000, height: 760))
            window.center()
            window.setFrameAutosaveName("Google Takeout")
            takeoutWindow = window
        }
        takeoutWindow?.makeKeyAndOrderFront(nil)
    }

    /// Opens Google's page for a part in the Takeout window.
    func showPage(for part: Part) {
        showTakeout()
        browser.show(part)
    }

    // MARK: Adding links

    @discardableResult
    func add(_ text: String) -> Int {
        let links = NewLink.read(text)
        guard !links.isEmpty else {
            message = "No http or https links in that."
            return 0
        }
        let added = queue.add(links)
        if added == 0 { message = links.count == 1 ? "That link is already in the list." : "Those links are already in the list." }
        return added
    }

    func addFromClipboard() {
        add(NSPasteboard.general.string(forType: .string) ?? "")
    }

    /// Links dropped on the list, or text files and web locations holding them.
    func addDropped(_ urls: [URL]) {
        var text: [String] = []
        for url in urls {
            if !url.isFileURL {
                text.append(url.absoluteString)
            } else if url.pathExtension.lowercased() == "webloc",
                      let data = try? Data(contentsOf: url),
                      let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                      let address = plist["URL"] as? String {
                text.append(address)
            } else if let contents = try? String(contentsOf: url, encoding: .utf8) {
                text.append(contents)
            }
        }
        add(text.joined(separator: "\n"))
    }

    /// What the clipboard holds, if it is links, to start the Add Links sheet with.
    var clipboardLinks: String {
        let text = NSPasteboard.general.string(forType: .string) ?? ""
        return NewLink.read(text).isEmpty ? "" : text
    }

    // MARK: Settings

    func setMaxActive(_ count: Int) {
        queue.maxActive = count
        defaults.set(count, forKey: "maxActive")
    }

    func setConnections(_ count: Int) {
        queue.connectionsPerFile = count
        defaults.set(count, forKey: "connectionsPerFile")
    }

    /// Only while nothing is unfinished, because partial files live inside the folder.
    var canMoveFolder: Bool { queue.parts.allSatisfy { $0.status == .done } }

    func chooseFolder() {
        guard let url = pick("Save finished downloads here", prompt: "Choose") else { return }
        queue.settings.folder = url
        folder = url
        defaults.set(url.path, forKey: "folder")
    }

    func addOwnedFolder() {
        guard let url = pick("Choose a folder where you keep finished Takeout files. Dernlerd only reads it.", prompt: "Look Here") else { return }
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
