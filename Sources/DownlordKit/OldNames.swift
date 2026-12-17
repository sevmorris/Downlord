import Foundation

/// The app was Doggy Bag in 0.1 and Dernlerd in 0.2. Its list and settings come along once, from the newest old name
/// that was used: Dernlerd 0.2 had already taken in Doggy Bag's, so Doggy Bag is read only when Dernlerd never ran.
/// The Google sign-in stays behind, in WebKit storage that belongs to the old name.
public enum OldNames {
    public struct Name: Sendable {
        /// Its folder in Application Support, its defaults domain, and the folder in Downloads it saved to when
        /// none was chosen.
        public var support: String
        public var domain: String
        public var downloads: String
    }

    /// Newest first.
    public static let all = [
        Name(support: "Dernlerd", domain: "io.github.sevmorris.Dernlerd", downloads: "Dernlerd"),
        Name(support: "Doggy Bag", domain: "io.github.sevmorris.DoggyBag", downloads: "Takeout"),
    ]

    static let flag = "movedFromOldNames"
    static let keys = ["folder", "ownedFolders", "maxActive", "connectionsPerFile"]

    /// Moves the list into `stateFile`'s folder and copies the settings into `defaults`. `domain` reads an old
    /// name's defaults; tests pass their own.
    public static func move(to stateFile: URL, defaults: UserDefaults, downloads: URL, names: [Name] = all,
                            domain: (String) -> [String: Any]? = { UserDefaults.standard.persistentDomain(forName: $0) }) {
        guard !defaults.bool(forKey: flag) else { return }
        defaults.set(true, forKey: flag)
        let files = FileManager.default
        let supportRoot = stateFile.deletingLastPathComponent().deletingLastPathComponent()
        for name in names {
            let oldFolder = supportRoot.appendingPathComponent(name.support)
            let oldState = oldFolder.appendingPathComponent(stateFile.lastPathComponent)
            var movedList = false
            if files.fileExists(atPath: oldState.path), !files.fileExists(atPath: stateFile.path) {
                try? files.createDirectory(at: stateFile.deletingLastPathComponent(), withIntermediateDirectories: true)
                movedList = (try? files.moveItem(at: oldState, to: stateFile)) != nil
                if (try? files.contentsOfDirectory(atPath: oldFolder.path))?.isEmpty == true { try? files.removeItem(at: oldFolder) }
            }
            let old = domain(name.domain) ?? [:]
            guard movedList || !old.isEmpty else { continue }
            for key in keys where defaults.object(forKey: key) == nil {
                if let value = old[key] { defaults.set(value, forKey: key) }
            }
            // Unfinished files are in the old default folder's Incomplete folder. Stay there so they are found.
            if movedList, defaults.string(forKey: "folder") == nil {
                defaults.set(downloads.appendingPathComponent(name.downloads).path, forKey: "folder")
            }
            return
        }
    }
}
