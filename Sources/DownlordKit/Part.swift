import Foundation

/// One download in the list.
public struct Part: Codable, Identifiable, Equatable, Sendable {
    public enum Status: String, Codable, Sendable {
        case waiting, downloading, retrying, checking, paused, failed, done

        /// A list saved by another version can hold a status this one doesn't know, as 0.5's `needsBrowser`. One such
        /// word must not cost the whole list, so it counts as waiting.
        public init(from decoder: Decoder) throws {
            self = Status(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .waiting
        }
    }

    public let id: String
    /// The link that was added.
    public var entryURL: URL
    /// Worked out from the link until the server gives one.
    public var fileName: String?
    public var total: Int64?
    public var received: Int64 = 0
    public var etag: String?
    /// Times the server began sending from byte 0.
    public var fullStarts = 0
    /// Times the server agreed to carry on mid-file.
    public var resumes = 0
    public var status: Status = .waiting
    public var note: String?
    public var finishedPath: String?
    /// What the finished file must hash to, when you gave one.
    public var checksum: Checksum?
    /// The byte ranges that download side by side, or nil for one connection from the start.
    public var segments: [Segment]?

    public init(id: String, entryURL: URL) {
        self.id = id
        self.entryURL = entryURL
    }

    enum CodingKeys: String, CodingKey {
        case id, entryURL, fileName, total, received, etag, fullStarts, resumes, status, note, finishedPath, checksum, segments
    }

    public var title: String { fileName ?? entryURL.host ?? entryURL.absoluteString }

    public var fraction: Double? {
        guard let total, total > 0 else { return nil }
        return min(1, Double(received) / Double(total))
    }
}

/// One connection's share of a file: bytes `start` through `end`, of which the first `done` are on disk.
public struct Segment: Codable, Equatable, Sendable {
    public let start: Int64
    public let end: Int64
    public var done: Int64 = 0

    public init(start: Int64, end: Int64, done: Int64 = 0) {
        self.start = start
        self.end = end
        self.done = done
    }

    public var length: Int64 { end - start + 1 }
    public var next: Int64 { start + done }
    public var isFinished: Bool { done >= length }

    /// Splits `total` bytes into `count` ranges as equal as they come.
    public static func plan(total: Int64, count: Int) -> [Segment] {
        let count = Int64(max(1, count))
        let share = total / count
        return (0..<count).map { number in
            Segment(start: number * share, end: number == count - 1 ? total - 1 : (number + 1) * share - 1)
        }
    }
}
