import CryptoKit
import Foundation

/// Puts Parakeet on this Mac: FluidInference's Core ML conversion, from Hugging Face at a fixed revision. Each file is
/// checked against the checksum written here before Hover loads it. Nothing about the user is sent.
public enum ParakeetDownload {
    struct File: Sendable {
        let path: String
        let size: Int64
        let sha256: String
    }

    public enum Failure: LocalizedError {
        case offline, space, damaged, storage
        public var errorDescription: String? {
            switch self {
            case .offline: return "The download stopped. Check your connection and try again."
            case .space: return "Not enough free space. The voice model needs about 1 GB while it installs."
            case .damaged: return "A downloaded file was damaged. Try again."
            case .storage: return "Hover couldn’t save the voice model on this Mac. Try again."
            }
        }
    }

    public static var size: Int64 { files.reduce(0) { $0 + $1.size } }

    /// Downloads what is missing, checks it, then moves the whole model into place. `progress` goes from 0 to 1 (any queue).
    /// Files that are complete stay for the next try when this one fails or is cancelled.
    public static func install(progress: @escaping @Sendable (Double) -> Void) async throws {
        try await install(files, from: source, to: Parakeet.directory, progress: progress)
    }

    static func install(_ files: [File], from source: URL, to home: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        let fm = FileManager.default
        let draft = home.deletingLastPathComponent().appendingPathComponent(home.lastPathComponent + ".download")
        do { try fm.createDirectory(at: draft, withIntermediateDirectories: true) } catch { throw Failure.storage }
        let total = files.reduce(0) { $0 + $1.size }
        var done: Int64 = 0
        let missing = try files.filter { file in
            try Task.checkCancellation()
            guard intact(draft.appendingPathComponent(file.path), file) else { return true }
            done += file.size
            return false
        }
        #if os(Windows) || os(Linux)
            let free = (try? fm.attributesOfFileSystem(forPath: draft.path))?[.systemFreeSize] as? Int64
        #else
            let free = (try? draft.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
        #endif
        // Core ML keeps its own compiled copy beside the model.
        if let free, free < 2 * (total - done) { throw Failure.space }
        for file in missing {
            let before = done
            let target = draft.appendingPathComponent(file.path)
            let fetched = try await Fetch.file(source.appendingPathComponent(file.path)) { progress(Double(before + min($0, file.size)) / Double(total)) }
            defer { try? fm.removeItem(at: fetched) }
            guard intact(fetched, file) else { throw Failure.damaged }
            do {
                try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                if fm.fileExists(atPath: target.path) { try fm.removeItem(at: target) }
                try fm.moveItem(at: fetched, to: target)
            } catch { throw Failure.storage }
            done += file.size
            progress(Double(done) / Double(total))
        }
        try Task.checkCancellation()
        do {
            if fm.fileExists(atPath: home.path) { try fm.removeItem(at: home) }
            try fm.moveItem(at: draft, to: home)
        } catch { throw Failure.storage }
    }

    static func intact(_ url: URL, _ file: File) -> Bool {
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, Int64(size) == file.size,
            let data = try? Data(contentsOf: url, options: .mappedIfSafe)
        else { return false }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() == file.sha256
    }
}

/// One file over HTTPS, with its progress. A dropped connection resumes where it stopped, twice.
private final class Fetch: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let progress: @Sendable (Int64) -> Void
    private let lock = NSLock()
    private var continuation: CheckedContinuation<URL, Error>?
    private var task: URLSessionDownloadTask?
    private var kept: Result<URL, Error>?

    private init(_ progress: @escaping @Sendable (Int64) -> Void) { self.progress = progress }

    static func file(_ url: URL, progress: @escaping @Sendable (Int64) -> Void) async throws -> URL {
        var resume: Data?
        for attempt in 0... {
            do { return try await Fetch(progress).run(url, resume: resume) } catch {
                try Task.checkCancellation()
                if let failure = error as? ParakeetDownload.Failure { throw failure }
                resume = (error as? URLError)?.downloadTaskResumeData
                guard attempt < 2 else { break }
                try await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
        throw ParakeetDownload.Failure.offline
    }

    private func run(_ url: URL, resume: Data?) async throws -> URL {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let task = resume.map { session.downloadTask(withResumeData: $0) } ?? session.downloadTask(with: url)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.withLock {
                    self.continuation = continuation; self.task = task
                }
                task.resume()
                if Task.isCancelled { task.cancel() }
            }
        } onCancel: {
            lock.withLock { self.task }?.cancel()
        }
    }

    func urlSession(
        _ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) { progress(totalBytesWritten) }

    /// The system deletes `location` when this returns.
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 200
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent("hover-voice-\(UUID().uuidString)")
        let result = Result<URL, Error> {
            guard (200..<300).contains(status) else { throw URLError(.badServerResponse) }
            do { try FileManager.default.moveItem(at: location, to: copy) } catch { throw ParakeetDownload.Failure.storage }
            return copy
        }
        lock.withLock { kept = result }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let (continuation, kept) = lock.withLock {
            defer { self.continuation = nil }
            return (self.continuation, self.kept)
        }
        if let error { continuation?.resume(throwing: error) } else { continuation?.resume(with: kept ?? .failure(URLError(.badServerResponse))) }
    }
}
