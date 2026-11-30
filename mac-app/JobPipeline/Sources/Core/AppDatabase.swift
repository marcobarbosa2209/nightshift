import Foundation
import GRDB

enum DBProblem: Sendable, Equatable {
    case missing(String)
    case locked
    case corrupt
    case schema
    case other(String)

    var title: String {
        switch self {
        case .missing: "The pipeline database isn't there yet"
        case .locked: "The database is busy"
        case .corrupt: "The database looks damaged"
        case .schema: "The database has an unexpected layout"
        case .other: "Couldn't open the database"
        }
    }
    var message: String {
        switch self {
        case .missing(let p): "Run the pipeline once (or point the app at the right folder in Settings, Paths). Looking for \(p)."
        case .locked: "Another process is holding the database. The app retries on its own; you can also try again now."
        case .corrupt: "SQLite reports the file is damaged. Restore state/jobs.db from a backup, or let the pipeline rebuild it."
        case .schema: "The tables don't match the shared schema. Update the pipeline or the app so both use the same version."
        case .other(let m): m
        }
    }
    static func classify(_ error: Error) -> DBProblem {
        let text = "\(error)".lowercased()
        if let e = error as? DatabaseError {
            switch e.resultCode.primaryResultCode {
            case .SQLITE_BUSY, .SQLITE_LOCKED: return .locked
            case .SQLITE_NOTADB, .SQLITE_CORRUPT: return .corrupt
            default: break
            }
        }
        if text.contains("locked") || text.contains("busy") { return .locked }
        if text.contains("not a database") || text.contains("malformed") { return .corrupt }
        return .other(error.localizedDescription)
    }
}

final class AppDatabase: Sendable {
    let pool: DatabasePool
    let path: String

    init(path: String) throws {
        var config = Configuration()
        config.busyMode = .timeout(5)
        config.label = "JobPipeline"
        // The UI awaits these queues constantly; run them at the UI's QoS so the main thread never waits on a
        // lower-priority database thread (Xcode's "Hang Risk" / priority inversion warning).
        config.qos = .userInitiated
        config.prepareDatabase { db in
            try db.execute(sql: "PRAGMA foreign_keys = ON")
        }
        self.pool = try DatabasePool(path: path, configuration: config)
        self.path = path
        let ok = try pool.read { db in try db.tableExists("applications") && db.tableExists("runs") && db.tableExists("events") }
        guard ok else { throw SchemaError() }
    }
    struct SchemaError: Error {}

    /// Opens an existing database. Never creates one.
    static func open(path: String) throws -> AppDatabase {
        guard FileManager.default.fileExists(atPath: path) else { throw MissingError(path: path) }
        return try AppDatabase(path: path)
    }
    struct MissingError: Error { let path: String }

    static func problem(for error: Error) -> DBProblem {
        if let m = error as? MissingError { return .missing(m.path) }
        if error is SchemaError { return .schema }
        return DBProblem.classify(error)
    }
}

/// Watches the WAL/db files for writes by other processes and tells GRDB about them, so ValueObservation
/// (which only sees in-process writes by itself) refreshes. Event driven, with a cheap stat fallback every 5 s.
final class ChangeWatcher: @unchecked Sendable {
    // Safety invariant: all mutable state is only touched on `queue`.
    private let queue = DispatchQueue(label: "jobpipeline.watcher")
    private var sources: [DispatchSourceFileSystemObject] = []
    private var timer: DispatchSourceTimer?
    private var signature = ""
    private var pending = false
    private let paths: [String]
    private let onChange: @Sendable () -> Void

    init(dbPath: String, onChange: @escaping @Sendable () -> Void) {
        self.paths = [dbPath + "-wal", dbPath]
        self.onChange = onChange
        queue.async { [self] in
            signature = currentSignature()
            arm()
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now() + 5, repeating: 5, leeway: .seconds(1))
            t.setEventHandler { [self] in check() }
            t.resume()
            timer = t
        }
    }

    func stop() {
        queue.async { [self] in
            sources.forEach { $0.cancel() }
            sources = []
            timer?.cancel()
            timer = nil
        }
    }

    private func currentSignature() -> String {
        paths.map { p in
            var st = stat()
            return stat(p, &st) == 0 ? "\(st.st_mtimespec.tv_sec).\(st.st_mtimespec.tv_nsec)-\(st.st_size)" : "-"
        }.joined(separator: "|")
    }

    private func arm() {
        sources.forEach { $0.cancel() }
        sources = paths.compactMap { p in
            let fd = open(p, O_EVTONLY)
            guard fd >= 0 else { return nil }
            let s = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .extend, .delete, .rename, .attrib], queue: queue)
            s.setEventHandler { [weak self] in self?.poke() }
            s.setCancelHandler { close(fd) }
            s.resume()
            return s
        }
    }

    private func poke() {
        guard !pending else { return }
        pending = true
        queue.asyncAfter(deadline: .now() + 0.25) { [self] in
            pending = false
            check()
        }
    }

    private func check() {
        let sig = currentSignature()
        if sources.count < paths.count { arm() }
        guard sig != signature else { return }
        if signature.contains("-") != sig.contains("-") { arm() }
        signature = sig
        onChange()
    }
}
