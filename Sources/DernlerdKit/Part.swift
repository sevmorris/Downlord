import Foundation

/// One download in the list: a Takeout part, or any other link.
public struct Part: Codable, Identifiable, Equatable, Sendable {
    public enum Status: String, Codable, Sendable {
        case waiting, downloading, retrying, checking, needsBrowser, paused, failed, done
    }

    /// The job of every download that is not a Takeout part. Each one has an id of its own.
    public static let plainJob = "file"

    public let id: String
    /// The Takeout export, or `plainJob`.
    public let job: String
    /// The part's number in its export, from 0, or the order a plain link was added in.
    public let index: Int
    /// The link that was added. A Takeout link is saved without its password proof.
    public var entryURL: URL
    /// Where Google last sent us for the bytes. Short-lived, so never saved.
    public var directURL: URL?
    public var fileName: String?
    /// False while `fileName` is only worked out from a link or from another part's name.
    public var nameConfirmed = false
    public var total: Int64?
    public var received: Int64 = 0
    public var etag: String?
    /// Times the server began sending from byte 0. Google allows five downloads of each archive.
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

    public init(id: String, job: String, index: Int, entryURL: URL) {
        self.id = id
        self.job = job
        self.index = index
        self.entryURL = entryURL
    }

    enum CodingKeys: String, CodingKey {
        case id, job, index, entryURL, fileName, nameConfirmed, total, received, etag, fullStarts, resumes, status, note,
             finishedPath, checksum, segments
    }

    public var isTakeout: Bool { job != Self.plainJob }

    public var title: String {
        if let fileName { return fileName }
        return isTakeout ? "Part \(index + 1)" : (entryURL.host ?? entryURL.absoluteString)
    }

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
