import DownlordKit
import SwiftUI

/// The one place the version is written; build.sh and release.sh read it for the Info.plist.
let appVersion = "0.6"

@main
struct DownlordApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        Window("Downlord", id: "main") {
            ContentView(model: delegate.model, queue: delegate.model.queue)
        }
        .defaultSize(width: 680, height: 600)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") { Task { await checkForUpdates() } }
            }
            CommandGroup(replacing: .newItem) {
                Button("Add Links…") { delegate.model.isAddingLinks = true }.keyboardShortcut("n")
            }
            CommandGroup(after: .pasteboard) {
                Button("Add Links from Clipboard") { delegate.model.addFromClipboard() }.keyboardShortcut("v", modifiers: [.command, .shift])
            }
            CommandGroup(before: .windowList) {
                MainWindowButton()
                Divider()
            }
        }
    }
}

/// Brings back the list after its window was closed.
private struct MainWindowButton: View {
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Button("Downlord") { openWindow(id: "main") }.keyboardShortcut("0")
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()

    func applicationDidFinishLaunching(_ notification: Notification) {
        model.start()
        Task { await checkForUpdates(silent: true) }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationWillTerminate(_ notification: Notification) {
        model.queue.save()
    }
}

@MainActor
final class AppModel: ObservableObject {
    let queue: DownloadQueue

    @Published private(set) var folder: URL
    @Published var isAddingLinks = false
    @Published var message: String?
    private let defaults: UserDefaults

    init() {
        let files = FileManager.default
        let downloads = files.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        let support = files.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Downlord")
        var settings = DownloadQueue.Settings(folder: downloads.appendingPathComponent("Downlord"),
                                              stateFile: support.appendingPathComponent("queue.json"))
        var defaults = UserDefaults.standard
        var isFake = false
        #if DEBUG
        // Gives the app its own folder, list and settings, to try it against tools/fake_server.py.
        if let root = ProcessInfo.processInfo.environment["DOWNLORD_FAKE_ROOT"].map({ URL(fileURLWithPath: $0) }) {
            settings = .init(folder: root.appendingPathComponent("Downloads"), stateFile: root.appendingPathComponent("queue.json"))
            settings.idleTimeout = 5
            settings.smallestSegment = 256 << 10
            defaults = UserDefaults(suiteName: "DownlordFake")!
            isFake = true
        }
        #endif
        if !isFake { OldNames.move(to: settings.stateFile, defaults: defaults, downloads: downloads) }
        if let saved = defaults.string(forKey: "folder"), !isFake { settings.folder = URL(fileURLWithPath: saved) }

        self.defaults = defaults
        folder = settings.folder
        queue = DownloadQueue(settings: settings)
        queue.userAgent = Self.userAgent
        let saved = defaults.integer(forKey: "maxActive")
        queue.maxActive = saved == 0 ? 3 : min(6, saved)
        let connections = defaults.integer(forKey: "connectionsPerFile")
        queue.connectionsPerFile = connections == 0 ? 4 : min(8, connections)
    }

    /// What Safari sends. Some servers turn away an app they don't know.
    private static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) "
        + "Version/\(ProcessInfo.processInfo.operatingSystemVersion.majorVersion).0 Safari/605.1.15"

    func start() { queue.start() }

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
