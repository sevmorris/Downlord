import Foundation

public struct TransferRequest: Sendable {
    public var url: URL
    public var partFile: URL
    public var expectedTotal: Int64?
    public var etag: String?
    public var cookies: [HTTPCookie]
    public var userAgent: String?
    public var hosts: HostPolicy
    public var idleTimeout: TimeInterval = 60
}

public struct TransferHead: Sendable {
    public var fileName: String?
    public var total: Int64?
    public var etag: String?
    /// True when Google carried on from our last byte rather than starting again.
    public var resumed: Bool
}

public enum TransferOutcome: Equatable, Sendable {
    case finished
    /// The connection dropped or the server had a bad moment. What we have is kept.
    case dropped(String)
    /// Google wants a password before it will send anything.
    case signIn
    /// Google sent a web page where the file should be.
    case webPage
    /// Trying again won't help.
    case refused(String)
    case diskTrouble(String)
    /// The caller stopped it at the headers.
    case stopped
}

/// One request for one part. It appends to the partial file and never shortens it unless the bytes
/// Google sends now differ from the ones it sent before.
final class Transfer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let request: TransferRequest
    private let onHead: @Sendable (TransferHead) async -> Bool
    private let onProgress: @Sendable (Int64) -> Void

    // Touched only on the session's serial delegate queue once the task has started.
    private var file: FileHandle?
    private var length: Int64 = 0
    private var position: Int64 = 0
    private var total: Int64?
    private var outcome: TransferOutcome?
    private var lastReport = Date.distantPast
    private var continuation: CheckedContinuation<TransferOutcome, Never>?

    init(_ request: TransferRequest,
         onHead: @escaping @Sendable (TransferHead) async -> Bool,
         onProgress: @escaping @Sendable (Int64) -> Void) {
        self.request = request
        self.onHead = onHead
        self.onProgress = onProgress
    }

    func run() async -> TransferOutcome {
        do {
            let files = FileManager.default
            try files.createDirectory(at: request.partFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            if !files.fileExists(atPath: request.partFile.path) {
                guard files.createFile(atPath: request.partFile.path, contents: nil) else {
                    return .diskTrouble("Can't create a file in the download folder.")
                }
            }
            let handle = try FileHandle(forUpdating: request.partFile)
            length = Int64(try handle.seekToEnd())
            file = handle
        } catch {
            return .diskTrouble(error.localizedDescription)
        }
        if let expected = request.expectedTotal, expected > 0, length == expected {
            try? file?.close()
            return .finished
        }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = request.idleTimeout
        configuration.timeoutIntervalForResource = 7 * 24 * 3600
        // Must stay off: with it on, macOS never applies the idle timeout, and a silent connection hangs for good.
        configuration.waitsForConnectivity = false
        configuration.urlCache = nil
        configuration.httpShouldSetCookies = true
        configuration.httpCookieAcceptPolicy = .always
        for cookie in request.cookies { configuration.httpCookieStorage?.setCookie(cookie) }

        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
        let task = session.dataTask(with: headers(for: request.url))

        let result = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                queue.addOperation {
                    self.continuation = continuation
                    task.resume()
                }
            }
        } onCancel: {
            task.cancel()
        }
        session.finishTasksAndInvalidate()
        return result
    }

    private func headers(for url: URL) -> URLRequest {
        var result = URLRequest(url: url)
        result.cachePolicy = .reloadIgnoringLocalCacheData
        // Counts from the last byte received.
        result.timeoutInterval = request.idleTimeout
        // Byte counts only mean something if nothing recompresses the file on the way.
        result.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        if let agent = request.userAgent { result.setValue(agent, forHTTPHeaderField: "User-Agent") }
        if length > 0 {
            result.setValue("bytes=\(length)-", forHTTPHeaderField: "Range")
            if let etag = request.etag, !etag.hasPrefix("W/") { result.setValue(etag, forHTTPHeaderField: "If-Range") }
        }
        return result
    }

    // MARK: URLSessionDataDelegate

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        if request.hosts.isSignIn(newRequest.url) {
            outcome = .signIn
            completionHandler(nil)
            task.cancel()
            return
        }
        var next = newRequest
        // URLSession drops Range on some redirects, and the last hop is the one that needs it.
        for name in ["Range", "If-Range", "Accept-Encoding", "User-Agent"] {
            next.setValue(task.originalRequest?.value(forHTTPHeaderField: name), forHTTPHeaderField: name)
        }
        completionHandler(next)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard outcome == nil, let http = response as? HTTPURLResponse else { return completionHandler(.cancel) }
        func stop(_ result: TransferOutcome) {
            outcome = result
            completionHandler(.cancel)
        }

        let isPage = ["text/html", "application/xhtml+xml"].contains(http.mimeType?.lowercased() ?? "")
        switch http.statusCode {
        case 200 where isPage:
            return stop(request.hosts.isSignIn(http.url) ? .signIn : .webPage)
        case 200:
            position = 0
            total = http.expectedContentLength > 0 ? http.expectedContentLength : nil
        case 206:
            guard let range = Self.contentRange(http.value(forHTTPHeaderField: "Content-Range")), range.start == length else {
                return stop(.refused("Google sent a different piece of the file than the one asked for."))
            }
            position = range.start
            total = range.total
        case 401:
            return stop(.signIn)
        case 416:
            return stop(.refused("Google says this part is shorter than what is already here. Start it over."))
        case 408, 425, 429, 500...599:
            return stop(.dropped("Google's server answered \(http.statusCode)."))
        default:
            return stop(isPage ? .webPage : .refused("Google refused the download (error \(http.statusCode))."))
        }
        if let expected = request.expectedTotal, let total, expected != total {
            return stop(.refused("This part changed size on Google's side, so the partial file no longer matches. Start it over."))
        }

        // Only trust a name the server actually gave; URLSession otherwise makes one up from the path.
        let named = http.value(forHTTPHeaderField: "Content-Disposition") != nil
        let head = TransferHead(fileName: named ? PartName.safe(http.suggestedFilename) : nil, total: total,
                                etag: http.value(forHTTPHeaderField: "ETag"), resumed: http.statusCode == 206)
        let queue = session.delegateQueue
        Task {
            let proceed = await onHead(head)
            queue.addOperation {
                if !proceed, self.outcome == nil { self.outcome = .stopped }
                completionHandler(proceed ? .allow : .cancel)
            }
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard outcome == nil, let file else { return }
        do {
            var incoming = data
            // Google started from 0 although we already have the beginning: compare instead of overwriting,
            // so a second drop can't leave us with less than we had.
            if position < length {
                let overlap = Int(min(Int64(incoming.count), length - position))
                try file.seek(toOffset: UInt64(position))
                let existing = try file.read(upToCount: overlap) ?? Data()
                if existing == incoming.prefix(overlap) {
                    position += Int64(overlap)
                    incoming = incoming.dropFirst(overlap)
                } else {
                    try file.truncate(atOffset: UInt64(position))
                    length = position
                }
            }
            if !incoming.isEmpty {
                try file.seek(toOffset: UInt64(position))
                try file.write(contentsOf: incoming)
                position += Int64(incoming.count)
                length = position
            }
        } catch {
            outcome = .diskTrouble(error.localizedDescription)
            dataTask.cancel()
            return
        }
        if Date().timeIntervalSince(lastReport) > 0.25 {
            lastReport = Date()
            onProgress(length)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        try? file?.synchronize()
        try? file?.close()
        file = nil
        onProgress(length)

        let result: TransferOutcome
        if let outcome {
            result = outcome
        } else if let error {
            result = .dropped(error.localizedDescription)
        } else if let total, length < total {
            result = .dropped("The connection closed early.")
        } else {
            result = .finished
        }
        continuation?.resume(returning: result)
        continuation = nil
    }

    static func contentRange(_ header: String?) -> (start: Int64, total: Int64?)? {
        guard let match = header?.wholeMatch(of: #/\s*bytes\s+(\d+)-(\d+)/(\d+|\*)\s*/#), let start = Int64(match.1) else { return nil }
        return (start, Int64(match.3))
    }
}
