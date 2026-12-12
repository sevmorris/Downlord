import Foundation

public struct Part: Codable, Identifiable, Equatable, Sendable {
    public enum Status: String, Codable, Sendable {
        case waiting, downloading, retrying, checking, needsBrowser, paused, failed, done
    }

    public let id: String
    public let job: String
    public let index: Int
    /// The link from the Takeout page. Saved without its password proof.
    public var entryURL: URL
    /// Where Google last sent us for the bytes. Short-lived, so never saved.
    public var directURL: URL?
    public var fileName: String?
    /// False while `fileName` is only worked out from another part's name.
    public var nameConfirmed = false
    public var total: Int64?
    public var received: Int64 = 0
    public var etag: String?
    /// Times Google began sending this part from byte 0. It allows five downloads of each archive.
    public var fullStarts = 0
    /// Times Google agreed to carry on mid-file.
    public var resumes = 0
    public var status: Status = .waiting
    public var note: String?
    public var finishedPath: String?

    public init(id: String, job: String, index: Int, entryURL: URL) {
        self.id = id
        self.job = job
        self.index = index
        self.entryURL = entryURL
    }

    enum CodingKeys: String, CodingKey {
        case id, job, index, entryURL, fileName, nameConfirmed, total, received, etag, fullStarts, resumes, status, note, finishedPath
    }

    public var title: String { fileName ?? "Part \(index + 1)" }

    public var fraction: Double? {
        guard let total, total > 0 else { return nil }
        return min(1, Double(received) / Double(total))
    }
}
