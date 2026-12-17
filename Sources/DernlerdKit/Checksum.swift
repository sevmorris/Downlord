import CryptoKit
import Foundation

/// A checksum you gave for a download. The algorithm follows from its length.
public struct Checksum: Codable, Equatable, Sendable {
    public enum Algorithm: String, Codable, Sendable {
        case md5 = "MD5", sha1 = "SHA-1", sha256 = "SHA-256", sha512 = "SHA-512"
    }

    public let algorithm: Algorithm
    /// Lowercase hex.
    public let value: String

    /// Takes hex on its own, or after a label such as `sha256:` or `SHA-256=`.
    public init?(_ text: String) {
        var hex = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let mark = hex.lastIndex(where: { $0 == ":" || $0 == "=" }) { hex = String(hex[hex.index(after: mark)...]) }
        guard !hex.isEmpty, hex.allSatisfy(\.isHexDigit) else { return nil }
        switch hex.count {
        case 32: algorithm = .md5
        case 40: algorithm = .sha1
        case 64: algorithm = .sha256
        case 128: algorithm = .sha512
        default: return nil
        }
        value = hex
    }

    public enum Verdict: Equatable, Sendable { case matches, differs, unreadable(String) }

    /// Reads the whole file, away from the main thread.
    public func check(_ file: URL) async -> Verdict {
        let algorithm = algorithm, value = value
        return await Task.detached(priority: .utility) {
            do {
                let handle = try FileHandle(forReadingFrom: file)
                defer { try? handle.close() }
                let found: String
                switch algorithm {
                case .md5: found = try Self.digest(Insecure.MD5.self, of: handle)
                case .sha1: found = try Self.digest(Insecure.SHA1.self, of: handle)
                case .sha256: found = try Self.digest(SHA256.self, of: handle)
                case .sha512: found = try Self.digest(SHA512.self, of: handle)
                }
                return found == value ? .matches : .differs
            } catch {
                return .unreadable(error.localizedDescription)
            }
        }.value
    }

    private static func digest<H: HashFunction>(_ kind: H.Type, of handle: FileHandle) throws -> String {
        var hasher = H()
        while let chunk = try handle.read(upToCount: 4 << 20), !chunk.isEmpty {
            if Task.isCancelled { throw CancellationError() }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

/// A link someone pasted, dropped or typed, with the checksum written next to it, if any.
public struct NewLink: Equatable, Sendable {
    public var url: URL
    public var checksum: Checksum?

    public init(url: URL, checksum: Checksum? = nil) {
        self.url = url
        self.checksum = checksum
    }

    /// Every http or https link in the text. A checksum on the same line belongs to the link before it.
    public static func read(_ text: String) -> [NewLink] {
        var found: [NewLink] = []
        for line in text.components(separatedBy: .newlines) {
            let firstOnLine = found.count
            for word in line.split(whereSeparator: \.isWhitespace) {
                let token = word.trimmingCharacters(in: CharacterSet(charactersIn: "<>\"'(),[]"))
                if let url = URL(string: token), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
                   url.host?.isEmpty == false {
                    found.append(NewLink(url: url))
                } else if let checksum = Checksum(token), let last = found.indices.last, last >= firstOnLine,
                          found[last].checksum == nil {
                    found[last].checksum = checksum
                }
            }
        }
        return found
    }
}
