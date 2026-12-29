import CryptoKit
import Foundation

/// Per-task log: ~/Library/Logs/Hover/<time>-<uuid>/{log.jsonl, recording, step-N.jpg, request-N.json}.
/// Never receives credentials.
///
/// Level (`defaults write io.holodive.agent logLevel off|metrics|debug`):
/// - `off`: nothing is written.
/// - `metrics` (default): timings, event types, command verbs and error events. No screenshots, and
///   no task, speech, transcript or typed text.
/// - `debug` (Record Tasks in the Hover menu): everything, including every screenshot the model saw and each request as it
///   was sent. Erased after `daysKept` days.
public final class TaskLog: @unchecked Sendable {
    public enum Level: String { case off, metrics, debug }

    public static var level: Level {
        Preferences.logLevel.flatMap(Level.init(rawValue:)) ?? .metrics
    }

    public let folder: URL
    public let level: Level
    private let file: FileHandle?
    private let start = Date()
    /// Pictures already written, by their digest. Used on `queue` only.
    private var pictures: [SHA256Digest: String] = [:]
    /// Disk writes happen here, off the agent's main actor.
    private let queue = DispatchQueue(label: "hover.tasklog", qos: .utility)

    /// HOVER_LOG_ROOT moves the logs elsewhere (benches keep their runs out of the field logs).
    public static var root: URL {
        if let custom = ProcessInfo.processInfo.environment["HOVER_LOG_ROOT"], !custom.isEmpty { return URL(fileURLWithPath: custom) }
        #if os(Windows) || os(Linux)
            return .applicationSupportDirectory.appendingPathComponent("Hover/Logs")
        #else
            return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Hover")
        #endif
    }

    /// Only these fields can reach the default log. Raw payloads belong in debug.
    struct Metrics: Encodable {
        var step, ms, firstActionMs, ttfbMs, totalMs, connectMs, tlsMs, travelMs, readMs, waitMs, overlapMs: Int?
        var bytes, prompt, cached, out, attempts, retry, rounds, length, presses, maxSteps, maxWidth: Int?
        var finished, change, p: Double?
        var ok, matched, reused, cancelled, hedged, reached, woke: Bool?

        fileprivate(set) var type: String?
        fileprivate(set) var t: TimeInterval?
        fileprivate(set) var text, line: String?
    }

    public init(task: String, level: Level = TaskLog.level) {
        self.level = level
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        folder = Self.root.appendingPathComponent(stamp + "-" + UUID().uuidString)
        if level == .off {
            file = nil
        } else {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appendingPathComponent("log.jsonl")
            FileManager.default.createFile(atPath: url.path, contents: nil)
            file = try? FileHandle(forWritingTo: url)
            if level == .debug { FileManager.default.createFile(atPath: folder.appendingPathComponent(Self.mark).path, contents: nil) }
        }
        event("task", ["text": task])
    }

    /// Only the length of the text field survives outside debug mode.
    public func event(_ type: String, _ fields: [String: Any] = [:]) {
        event(type, metrics: Metrics(), debug: fields)
    }

    func event(_ type: String, metrics: Metrics, debug: [String: Any] = [:], command: Command? = nil) {
        guard let file else { return }
        guard let data = try? Self.encode(type, elapsed: Date().timeIntervalSince(start), level: level, metrics: metrics, debug: debug, command: command) else {
            return
        }
        queue.async { file.write(data + Data("\n".utf8)) }
    }

    static func encode(_ type: String, elapsed: TimeInterval, level: Level, metrics: Metrics, debug: [String: Any], command: Command?) throws -> Data {
        var record = metrics
        record.type = type
        record.t = (elapsed * 1000).rounded() / 1000
        if level == .metrics {
            record.line = command?.logVerb
            record.text = (debug["text"] as? String).map { "(\($0.count) chars)" }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let data = try encoder.encode(record)
        guard level == .debug, !debug.isEmpty else { return data }

        // Debug logs retain the original flat JSON format used by benchmark readers.
        let fields = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
        let payload = debug.merging(fields) { _, metric in metric }
        return try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
    }

    public func frame(_ step: Int, _ jpeg: Data) {
        guard level == .debug else { return }
        let url = folder.appendingPathComponent("step-\(step).jpg")
        queue.async {
            try? jpeg.write(to: url)
            self.pictures[SHA256.hash(data: jpeg)] = url.lastPathComponent
        }
        event("frame", metrics: .init(step: step, bytes: jpeg.count))
    }

    // MARK: requests to ask again

    /// The request of a step as Holo gets it, to ask it again later (`request-N.json`; pictures are in files next to it).
    /// `asked`: the user's request. `prompt`: how much of the system message is Hover's own prompt, the rest being about
    /// this Mac. The key is in a header, not in the body.
    func request(_ step: Int, _ body: [String: Any], asked: String, prompt: Int) {
        guard level == .debug else { return }
        let record = UncheckedRecord(value: ["asked": asked, "prompt": prompt, "body": body])
        queue.async {
            let light = self.withoutPictures(record.value)
            guard let data = try? JSONSerialization.data(withJSONObject: light, options: [.sortedKeys]) else { return }
            try? data.write(to: self.folder.appendingPathComponent("request-\(step).json"))
        }
    }

    /// Built once, then only read, on the log's queue.
    private struct UncheckedRecord: @unchecked Sendable { let value: Any }

    private static let inline = "data:image/jpeg;base64,"

    private func withoutPictures(_ value: Any) -> Any {
        if let object = value as? [String: Any] { return object.mapValues(withoutPictures) }
        if let list = value as? [Any] { return list.map(withoutPictures) }
        guard let text = value as? String, text.hasPrefix(Self.inline), let jpeg = Data(base64Encoded: String(text.dropFirst(Self.inline.count)))
        else { return value }
        let digest = SHA256.hash(data: jpeg)
        if let name = pictures[digest] { return name }
        let name = "picture-\(pictures.count + 1).jpg"
        guard (try? jpeg.write(to: folder.appendingPathComponent(name))) != nil else { return value }
        pictures[digest] = name
        return name
    }

    public static let daysKept = 3
    /// In the folder of a recorded task: words heard, or a screenshot, are there even if Holo was never asked.
    private static let mark = "recording"

    /// Erases the recorded tasks older than `daysKept` days. The default logs, without words or screenshots, stay.
    public static func eraseOldRecordings(in root: URL = TaskLog.root, now: Date = Date()) {
        let files = FileManager.default
        for folder in (try? files.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] {
            let log = folder.appendingPathComponent("log.jsonl")
            guard let names = try? files.contentsOfDirectory(atPath: folder.path),
                let written = (try? files.attributesOfItem(atPath: log.path))?[.modificationDate] as? Date,
                now.timeIntervalSince(written) > Double(daysKept) * 86_400,
                names.contains(where: { $0 == mark || $0.hasPrefix("request-") || $0.hasPrefix("step-") }) || holdsWords(log)
            else { continue }
            try? files.removeItem(at: folder)
        }
    }

    /// Recordings made before the mark: their log starts with the words of the task, a default log with how many letters they have
    /// ("(14 chars)", see `encode`). A log that cannot be read stays.
    private static func holdsWords(_ log: URL) -> Bool {
        guard let file = try? FileHandle(forReadingFrom: log) else { return false }
        defer { try? file.close() }
        guard let start = try? file.read(upToCount: 1 << 20), let line = start.split(separator: UInt8(ascii: "\n")).first,
            let event = try? JSONSerialization.jsonObject(with: line) as? [String: Any], event["type"] as? String == "task",
            let text = event["text"] as? String
        else { return false }
        return text.range(of: #"^\([0-9]+ chars\)$"#, options: .regularExpression) == nil
    }
}
