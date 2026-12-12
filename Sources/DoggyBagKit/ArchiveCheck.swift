import Foundation

/// Reads the whole archive and compares every checksum inside it, using the tools macOS ships.
public enum ArchiveCheck {
    /// Nil means the archive is sound; otherwise, what is wrong with it.
    public static func problem(with file: URL, named name: String) async -> String? {
        let tool: (path: String, arguments: [String])
        let lowered = name.lowercased()
        if lowered.hasSuffix(".zip") {
            tool = ("/usr/bin/unzip", ["-tqq", file.path])
        } else if lowered.hasSuffix(".tgz") || lowered.hasSuffix(".gz") {
            tool = ("/usr/bin/gzip", ["-t", file.path])
        } else {
            return nil
        }
        return await withCheckedContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: tool.path)
            process.arguments = tool.arguments
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            process.terminationHandler = { finished in
                // unzip's 1 is a warning about odd but readable data.
                let sound = finished.terminationReason == .exit
                    && (finished.terminationStatus == 0 || (finished.terminationStatus == 1 && lowered.hasSuffix(".zip")))
                continuation.resume(returning: sound ? nil : "The archive is damaged (check failed with \(finished.terminationStatus)).")
            }
            do { try process.run() } catch {
                process.terminationHandler = nil
                continuation.resume(returning: "Couldn't run the archive check: \(error.localizedDescription)")
            }
        }
    }
}
