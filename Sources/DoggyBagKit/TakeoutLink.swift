import Foundation

/// Which hosts count as Takeout and as Google's sign-in. Only tests and debug builds change it.
public struct HostPolicy: Sendable {
    public var entryHosts: Set<String>
    public var directHostSuffixes: [String]
    public var signInHosts: Set<String>
    public var startPage: URL

    public init(entryHosts: Set<String>, directHostSuffixes: [String], signInHosts: Set<String>, startPage: URL) {
        self.entryHosts = entryHosts
        self.directHostSuffixes = directHostSuffixes
        self.signInHosts = signInHosts
        self.startPage = startPage
    }

    public static let google = HostPolicy(
        entryHosts: ["takeout.google.com"],
        directHostSuffixes: ["usercontent.google.com", "googleusercontent.com"],
        signInHosts: ["accounts.google.com"],
        startPage: URL(string: "https://takeout.google.com/manage")!
    )

    /// The local stand-in: `localhost` plays Takeout and the file host, `127.0.0.1` plays sign-in.
    public static func local(port: Int) -> HostPolicy {
        HostPolicy(entryHosts: ["localhost"], directHostSuffixes: ["localhost"], signInHosts: ["127.0.0.1"],
                   startPage: URL(string: "http://localhost:\(port)/manage")!)
    }

    public func isSignIn(_ url: URL?) -> Bool {
        guard let host = url?.host?.lowercased() else { return false }
        return signInHosts.contains(host)
    }

    /// The host that serves the bytes, as opposed to the page that links to them.
    public func isDirectDownload(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased(), url.path.hasPrefix("/download") else { return false }
        return directHostSuffixes.contains { host == $0 || host.hasSuffix("." + $0) }
    }
}

/// One part's link on the Takeout page: `…/takeout/download?j=<export>&i=<part>&…`. `i` starts at 0.
public struct TakeoutLink: Equatable, Sendable {
    public let job: String
    public let index: Int
    public let url: URL

    public init?(_ url: URL, hosts: HostPolicy) {
        guard let host = url.host?.lowercased(),
              hosts.entryHosts.contains(host) || hosts.isDirectDownload(url),
              url.path.contains("/download"),
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              let job = items.first(where: { $0.name == "j" })?.value, !job.isEmpty,
              let index = items.first(where: { $0.name == "i" })?.value.flatMap(Int.init), index >= 0
        else { return nil }
        self.job = job
        self.index = index
        self.url = url
    }

    public var partID: String { "\(job)#\(index)" }

    /// The same link for another part of the export.
    public func sibling(_ index: Int) -> URL {
        Self.setting(["i": String(index)], on: url)
    }

    /// `rapt` is Google's proof that you just typed your password, so it never goes to disk.
    public static func withoutProof(_ url: URL) -> URL { setting(["rapt": nil], on: url) }

    static func setting(_ values: [String: String?], on url: URL) -> URL {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        var items = parts.queryItems ?? []
        for (name, value) in values {
            let position = items.firstIndex { $0.name == name }
            items.removeAll { $0.name == name }
            if let value {
                items.insert(URLQueryItem(name: name, value: value), at: min(position ?? items.count, items.count))
            }
        }
        parts.queryItems = items.isEmpty ? nil : items
        return parts.url ?? url
    }
}

public enum PartName {
    /// Takes the last path component only, so a name from the server can't leave the folder.
    public static func safe(_ name: String?) -> String? {
        guard let name else { return nil }
        var last = (name as NSString).lastPathComponent
            .components(separatedBy: CharacterSet(charactersIn: "/:\\").union(.controlCharacters)).joined(separator: "-")
        while last.hasPrefix(".") { last.removeFirst() }
        return last.isEmpty ? nil : last
    }

    /// `takeout-…-1-021.zip` is part 20 (counting from 0), so part 21 must be `takeout-…-1-022.zip`.
    /// Returns nil unless the known name really does follow that pattern.
    public static func predict(index: Int, from known: String, at knownIndex: Int) -> String? {
        guard let match = known.wholeMatch(of: #/(.*-)(\d{3,})(\.[A-Za-z0-9]+)/#),
              Int(match.2) == knownIndex + 1 else { return nil }
        let digits = String(index + 1)
        let padding = String(repeating: "0", count: max(0, match.2.count - digits.count))
        return match.1 + padding + digits + match.3
    }
}
