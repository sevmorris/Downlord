import Foundation

@MainActor
public final class DownloadQueue: ObservableObject {
    public struct Settings: Sendable {
        /// Finished files go here, and partial ones in its `Incomplete` folder.
        public var folder: URL
        public var stateFile: URL
        public var idleTimeout: TimeInterval = 60
        /// Seconds to wait before retry number n (from 1).
        public var delay: @Sendable (Int) -> TimeInterval = { min(120, pow(2, Double($0))) * Double.random(in: 0.8...1.2) }
        /// A file is split between connections only when each would get at least this much.
        public var smallestSegment: Int64 = 8 << 20

        public init(folder: URL, stateFile: URL) {
            self.folder = folder
            self.stateFile = stateFile
        }
    }

    /// A server may start from zero this often before we give up on it carrying on mid-file.
    public static let automaticStarts = 10
    static let pageInstead = "The server sent a web page instead of the file. Open the link in a browser to see why."
    static let signInFirst = "The server wants you to sign in first, and Downlord can't. Download this one in a browser."

    @Published public private(set) var parts: [Part] = []
    @Published public private(set) var bytesPerSecond: Double = 0
    @Published public private(set) var isPaused = false
    @Published public var maxActive = 3 { didSet { pump() } }
    /// Connections for one file, when its server can send pieces of it.
    @Published public var connectionsPerFile = 4

    public var settings: Settings
    public var userAgent: String?

    private var tasks: [String: Task<Void, Never>] = [:]
    private var allowedStarts: [String: Int] = [:]
    private var ignoresRanges: Set<String> = []
    private var noSegments: Set<String> = []
    private var rates: [String: (time: Date, bytes: Int64, rate: Double)] = [:]
    private var awake: NSObjectProtocol?
    private var speedometer: Task<Void, Never>?
    private var lastSave = Date.distantPast

    public init(settings: Settings) {
        self.settings = settings
        load()
    }

    // MARK: Adding

    /// Adds pasted or dropped links. A link already waiting in the list is not added twice.
    @discardableResult
    public func add(_ links: [NewLink]) -> Int {
        var added = 0
        for new in links {
            guard !parts.contains(where: { $0.entryURL == new.url && $0.status != .done }) else { continue }
            var part = Part(id: UUID().uuidString, entryURL: new.url)
            part.fileName = Self.nameInLink(new.url)
            part.checksum = new.checksum
            parts.append(part)
            added += 1
        }
        save()
        pump()
        return added
    }

    /// The last part of the path, if it looks like a file's name. The server's own name replaces it.
    static func nameInLink(_ url: URL) -> String? {
        let last = url.lastPathComponent
        guard last != "/", last.contains(".") else { return nil }
        return PartName.safe(last)
    }

    // MARK: Controls

    public func pause(_ id: String) {
        tasks[id]?.cancel()
        update(id) { if $0.status != .done { $0.status = .paused; $0.note = nil } }
        save()
        pump()
    }

    /// Tries again from where the download stopped, even past the automatic limit.
    public func resume(_ id: String) {
        guard let part = part(id), ![.done, .downloading, .checking].contains(part.status) else { return }
        // A task that is waiting to retry, or still winding down from a pause, hands over when it ends.
        tasks[id]?.cancel()
        allowedStarts[id] = max(Self.automaticStarts, part.fullStarts + 1)
        update(id) { $0.status = .waiting; $0.note = nil }
        save()
        pump()
    }

    /// Throws the partial file away and asks for the whole file again.
    public func startOver(_ id: String) {
        guard tasks[id] == nil else { return }
        try? FileManager.default.removeItem(at: partFile(for: id))
        update(id) {
            $0.received = 0; $0.total = nil; $0.etag = nil; $0.finishedPath = nil; $0.segments = nil; $0.status = .paused
        }
        resume(id)
    }

    /// Nil removes it. A finished download keeps the checksum it was checked against.
    public func setChecksum(_ checksum: Checksum?, for id: String) {
        update(id) { if $0.status != .done && $0.status != .checking { $0.checksum = checksum } }
        save()
    }

    public func remove(_ id: String) {
        tasks[id]?.cancel()
        if part(id)?.status != .done { try? FileManager.default.removeItem(at: partFile(for: id)) }
        parts.removeAll { $0.id == id }
        save()
        pump()
    }

    public func pauseAll() {
        isPaused = true
        for (id, task) in tasks {
            task.cancel()
            update(id) { if $0.status != .done { $0.status = .waiting; $0.note = nil } }
        }
        save()
    }

    public func resumeAll() {
        isPaused = false
        for part in parts where part.status == .paused || part.status == .failed { resume(part.id) }
        pump()
    }

    public func clearFinished() {
        parts.removeAll { $0.status == .done }
        save()
    }

    public var activeCount: Int { tasks.count }
    public func part(_ id: String) -> Part? { parts.first { $0.id == id } }

    // MARK: Running

    private func pump() {
        defer { holdAwake(!tasks.isEmpty) }
        guard !isPaused else { return }
        for part in parts where part.status == .waiting && tasks[part.id] == nil {
            if tasks.count >= max(1, maxActive) { break }
            let id = part.id
            tasks[id] = Task { [weak self] in
                await self?.run(id)
                self?.tasks[id] = nil
                self?.rates[id] = nil
                self?.pump()
            }
        }
    }

    private func run(_ id: String) async {
        var failures = 0
        var emptyAnswers = 0
        while !Task.isCancelled, let part = part(id) {
            if let shortage = spaceProblem(for: part) { return fail(id, shortage) }

            let before = self.part(id)?.received ?? 0
            update(id) { $0.status = .downloading; $0.note = nil }
            let (outcome, answered) = part.segments == nil ? await attempt(id) : await attemptSegments(id)
            guard !Task.isCancelled, let now = self.part(id) else { return }
            if now.received > before { failures = 0; emptyAnswers = 0 }

            switch outcome {
            case .finished:
                return await finish(id)
            case .stopped:
                continue
            case .rangesRefused:
                // Pieces written side by side are only good if they all come from the same file. Start again,
                // on one connection, from zero.
                noSegments.insert(id)
                try? FileManager.default.removeItem(at: partFile(for: id))
                update(id) { $0.segments = nil; $0.received = 0; $0.etag = nil; $0.fullStarts += 1 }
                save()
                continue
            case .refused(let reason), .diskTrouble(let reason):
                return fail(id, reason)
            case .signIn:
                return fail(id, Self.signInFirst)
            case .webPage:
                return fail(id, Self.pageInstead)
            case .dropped(let reason):
                failures += 1
                if answered, now.received <= before { emptyAnswers += 1 }
                let nextStartsOver = now.segments == nil && (now.received == 0 || ignoresRanges.contains(id))
                if nextStartsOver, now.fullStarts >= (allowedStarts[id] ?? Self.automaticStarts) {
                    return fail(id, "Stopped after \(now.fullStarts) starts from zero: this server doesn't carry on mid-file. \(reason)")
                }
                if emptyAnswers >= 5 { return fail(id, "The server answered five times without sending anything new. \(reason)") }
                let wait = settings.delay(failures)
                update(id) {
                    $0.status = .retrying
                    $0.note = "\(reason) Trying again in \(max(1, Int(wait.rounded()))) s."
                }
                save()
                try? await Task.sleep(for: .seconds(wait))
            }
        }
    }

    /// One connection, carrying on from the end of the partial file.
    private func attempt(_ id: String) async -> (TransferOutcome, answered: Bool) {
        guard let part = part(id) else { return (.stopped, false) }
        let request = TransferRequest(url: part.entryURL, partFile: partFile(for: id), expectedTotal: part.total,
                                      etag: part.etag, userAgent: userAgent, idleTimeout: settings.idleTimeout)
        let transfer = Transfer(request) { [weak self] head in
            await self?.received(head, for: id) ?? false
        } onProgress: { [weak self] bytes in
            Task { @MainActor in self?.progressed(id, to: bytes) }
        }
        let outcome = await transfer.run()
        // Progress messages can still be in flight, so read the truth from the disk.
        let bytes = size(of: partFile(for: id))
        update(id) { $0.received = bytes }
        return (outcome, transfer.accepted)
    }

    /// Every unfinished segment at once. The first one to fail stops the rest, which keep what they have.
    private func attemptSegments(_ id: String) async -> (TransferOutcome, answered: Bool) {
        guard let part = part(id), let segments = part.segments, let total = part.total else { return (.stopped, false) }
        let file = partFile(for: id)
        do {
            try prepare(file, length: total)
        } catch {
            return (.diskTrouble(error.localizedDescription), false)
        }
        if segments.contains(where: { $0.done > 0 }) { update(id) { $0.resumes += 1 } }
        let base = TransferRequest(url: part.entryURL, partFile: file, expectedTotal: total, etag: part.etag,
                                   userAgent: userAgent, idleTimeout: settings.idleTimeout)
        let report: @Sendable (Int, Int64) -> Void = { [weak self] number, position in
            Task { @MainActor in self?.segmentProgressed(id, number, to: position) }
        }
        return await withTaskGroup(of: (Int, TransferOutcome, Int64, Bool).self) { group in
            for (number, segment) in segments.enumerated() where !segment.isFinished {
                var ranged = base
                ranged.range = segment.next...segment.end
                let request = ranged
                group.addTask {
                    let transfer = Transfer(request) { _ in true } onProgress: { report(number, $0) }
                    let outcome = await transfer.run()
                    return (number, outcome, transfer.reached, transfer.accepted)
                }
            }
            var result = TransferOutcome.finished
            var answered = false
            for await (number, outcome, reached, accepted) in group {
                answered = answered || accepted
                record(id, number, reached: reached)
                if outcome != .finished, result == .finished {
                    result = outcome
                    group.cancelAll()
                }
            }
            save()
            return (result, answered)
        }
    }

    /// Makes the partial file its full length, so each segment can write in its own place.
    private func prepare(_ file: URL, length: Int64) throws {
        let files = FileManager.default
        try files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !files.fileExists(atPath: file.path) { _ = files.createFile(atPath: file.path, contents: nil) }
        guard size(of: file) != length else { return }
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.truncate(atOffset: UInt64(length))
    }

    /// Called at the response headers. Returning false hangs up before the body.
    private func received(_ head: TransferHead, for id: String) -> Bool {
        guard let part = part(id) else { return false }
        if !head.resumed, part.received == 0, let plan = segmentPlan(for: part, head: head) {
            // Hang up and come back with one request per segment.
            update(id) {
                if let name = head.fileName { $0.fileName = name }
                $0.total = head.total
                $0.etag = head.etag
                $0.segments = plan
            }
            save()
            return false
        }
        if head.resumed {
            ignoresRanges.remove(id)
        } else if part.received > 0 {
            ignoresRanges.insert(id)
        }
        update(id) {
            if head.resumed { $0.resumes += 1 } else { $0.fullStarts += 1 }
            if let name = head.fileName { $0.fileName = name }
            if let total = head.total { $0.total = total }
            $0.etag = head.etag
        }
        save()
        return true
    }

    private func segmentPlan(for part: Part, head: TransferHead) -> [Segment]? {
        guard connectionsPerFile > 1, !noSegments.contains(part.id), head.acceptsRanges,
              let total = head.total, settings.smallestSegment > 0 else { return nil }
        let count = Int(min(Int64(connectionsPerFile), total / settings.smallestSegment))
        return count > 1 ? Segment.plan(total: total, count: count) : nil
    }

    private func progressed(_ id: String, to bytes: Int64) {
        guard tasks[id] != nil, part(id)?.status == .downloading else { return }
        update(id) { $0.received = max($0.received, bytes) }
        noteRate(id, bytes)
    }

    private func segmentProgressed(_ id: String, _ number: Int, to position: Int64) {
        guard tasks[id] != nil, part(id)?.status == .downloading else { return }
        record(id, number, reached: position)
        if let bytes = part(id)?.received { noteRate(id, bytes) }
    }

    /// Never moves a segment backwards, so a late message can't undo a newer one.
    private func record(_ id: String, _ number: Int, reached position: Int64) {
        update(id) {
            guard var segments = $0.segments, segments.indices.contains(number) else { return }
            let segment = segments[number]
            guard position >= segment.start else { return }
            segments[number].done = max(segment.done, min(segment.length, position - segment.start))
            $0.segments = segments
            $0.received = segments.reduce(0) { $0 + $1.done }
        }
    }

    private func noteRate(_ id: String, _ bytes: Int64) {
        let now = Date()
        if let last = rates[id] {
            let elapsed = now.timeIntervalSince(last.time)
            if elapsed > 1 {
                let rate = Double(max(0, bytes - last.bytes)) / elapsed
                rates[id] = (now, bytes, last.rate == 0 ? rate : last.rate * 0.6 + rate * 0.4)
            }
        } else {
            rates[id] = (now, bytes, 0)
        }
        if now.timeIntervalSince(lastSave) > 5 { save() }
    }

    private func finish(_ id: String) async {
        guard let part = part(id) else { return }
        update(id) { $0.status = .checking; $0.note = nil }
        let file = partFile(for: id)
        let name = part.fileName ?? "download"
        if let problem = await ArchiveCheck.problem(with: file, named: name) {
            return fail(id, "\(problem) Start it over to download it again.")
        }
        guard !Task.isCancelled else { return }
        if let checksum = part.checksum {
            update(id) { $0.note = "Checking its \(checksum.algorithm.rawValue)" }
            switch await checksum.check(file) {
            case .matches: break
            case .differs:
                return fail(id, "Its \(checksum.algorithm.rawValue) doesn't match the one you gave, so this isn't the file it describes. Start it over to download it again, or check the checksum.")
            case .unreadable(let reason):
                return fail(id, "Couldn't check its \(checksum.algorithm.rawValue): \(reason)")
            }
            guard !Task.isCancelled else { return }
        }
        do {
            let target = try freeName(name)
            try FileManager.default.moveItem(at: file, to: target)
            update(id) {
                $0.status = .done
                $0.note = part.checksum.map { "\($0.algorithm.rawValue) matches." }
                $0.finishedPath = target.path
                $0.received = $0.total ?? $0.received
                $0.segments = nil
            }
            save()
        } catch {
            fail(id, error.localizedDescription)
        }
    }

    private func fail(_ id: String, _ reason: String) {
        update(id) { $0.status = .failed; $0.note = reason }
        save()
    }

    // MARK: Disk

    public func partFile(for id: String) -> URL {
        let name = String(id.map { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") ? $0 : "_" })
        return settings.folder.appendingPathComponent("Incomplete", isDirectory: true).appendingPathComponent(name + ".part")
    }

    /// What is really on disk for a part. A segmented file is full length from the start, so its segments say how much
    /// of it is real; if the file has gone, so has their progress.
    private func measure(_ part: Part) -> Part {
        var part = part
        let bytes = size(of: partFile(for: part.id))
        if var segments = part.segments {
            if bytes != part.total {
                for number in segments.indices { segments[number].done = 0 }
                part.segments = segments
            }
            part.received = segments.reduce(0) { $0 + $1.done }
        } else {
            part.received = bytes
        }
        return part
    }

    private func size(of file: URL) -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? NSNumber)?.int64Value ?? 0
    }

    private func freeName(_ name: String) throws -> URL {
        let files = FileManager.default
        let stem = (name as NSString).deletingPathExtension, ending = (name as NSString).pathExtension
        for number in 1...999 {
            let candidate = number == 1 ? name : "\(stem) \(number)" + (ending.isEmpty ? "" : ".\(ending)")
            let url = settings.folder.appendingPathComponent(candidate)
            if !files.fileExists(atPath: url.path) { return url }
        }
        throw CocoaError(.fileWriteFileExists)
    }

    private func spaceProblem(for part: Part) -> String? {
        guard let total = part.total,
              let free = try? settings.folder.deletingLastPathComponent()
                .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage,
              free > 0, free < total - part.received + 500_000_000 else { return nil }
        return "Not enough free space for this file. Free some up, then resume."
    }

    private func holdAwake(_ busy: Bool) {
        if busy, awake == nil {
            awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled],
                                                          reason: "Downloading files")
            speedometer = Task { [weak self] in
                while !Task.isCancelled {
                    // A connection that has gone quiet counts as zero, not as its last good speed.
                    self?.bytesPerSecond = self?.rates.values.filter { $0.time.timeIntervalSinceNow > -3 }.reduce(0) { $0 + $1.rate } ?? 0
                    try? await Task.sleep(for: .seconds(1))
                }
            }
        } else if !busy, let token = awake {
            ProcessInfo.processInfo.endActivity(token)
            awake = nil
            speedometer?.cancel()
            bytesPerSecond = 0
        }
    }

    // MARK: Saving

    private func update(_ id: String, _ change: (inout Part) -> Void) {
        guard let position = parts.firstIndex(where: { $0.id == id }) else { return }
        var copy = parts[position]
        change(&copy)
        if copy != parts[position] { parts[position] = copy }
    }

    public func save() {
        lastSave = Date()
        do {
            try FileManager.default.createDirectory(at: settings.stateFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(parts).write(to: settings.stateFile, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: settings.stateFile.path)
        } catch {
            NSLog("Downlord couldn't save its list: \(error.localizedDescription)")
        }
    }

    private func load() {
        guard let data = try? Data(contentsOf: settings.stateFile),
              let saved = try? JSONDecoder().decode([Part].self, from: data) else { return }
        parts = saved.map { saved in
            guard saved.status != .done else { return saved }
            var part = measure(saved)
            if part.status != .paused && part.status != .failed { part.status = .waiting; part.note = nil }
            return part
        }
    }

    /// Carries on with whatever was unfinished when the app last quit.
    public func start() { pump() }
}
