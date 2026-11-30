import Foundation
import SwiftUI
import Synchronization

struct RunOptions: Sendable, Equatable {
    var live = false
    var limit = 40
    var sources: Set<String> = ["ats", "itjobs", "composio", "spontaneous"]
    var discoverMinutes = 0
    var onlyURL = ""

    static let allSources = ["ats", "itjobs", "composio", "discover", "spontaneous"]

    func arguments(paths: Paths) -> [String] {
        var a = [paths.runNight, live ? "--live" : "--dry-run", "--limit", "\(limit)"]
        let ordered = Self.allSources.filter { sources.contains($0) }
        a += ["--sources", ordered.joined(separator: ",")]
        if sources.contains("discover") && discoverMinutes > 0 { a += ["--discover-minutes", "\(discoverMinutes)"] }
        let u = onlyURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if !u.isEmpty { a += ["--only-url", u] }
        a += ["--trigger", "app"]
        return a
    }
}

private final class ErrBuffer: Sendable {
    private let m = Mutex("")
    func append(_ s: String) { m.withLock { $0 = String(($0 + s).suffix(2000)) } }
    var text: String { m.withLock { $0 } }
}

@MainActor @Observable
final class RunController {
    enum State: Equatable { case idle, starting, running, stopping }
    var state: State = .idle
    var error: String?
    @ObservationIgnored weak var model: AppModel?
    @ObservationIgnored private var process: Process?

    var isBusy: Bool { state != .idle }

    func start(_ options: RunOptions) {
        guard let model, state == .idle else { return }
        let paths = model.paths
        guard FileManager.default.fileExists(atPath: paths.python), FileManager.default.fileExists(atPath: paths.runNight) else {
            error = "The pipeline isn't installed at \(paths.pipeline). Check the folder in Settings, Paths."
            return
        }
        error = nil
        let p = Process()
        p.executableURL = URL(fileURLWithPath: paths.python)
        p.arguments = options.arguments(paths: paths)
        p.currentDirectoryURL = URL(fileURLWithPath: paths.root)
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        p.environment = env
        let err = Pipe()
        let buf = ErrBuffer()
        err.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            if !d.isEmpty { buf.append(String(decoding: d, as: UTF8.self)) }
        }
        p.standardError = err
        p.standardOutput = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        p.terminationHandler = { [weak self] proc in
            err.fileHandleForReading.readabilityHandler = nil
            let status = proc.terminationStatus
            let signaled = proc.terminationReason == .uncaughtSignal
            let text = buf.text
            Task { @MainActor in self?.finished(status: status, signaled: signaled, stderr: text) }
        }
        do {
            try p.run()
            process = p
            animate(.smooth) { state = .starting }
        } catch {
            self.error = "Couldn't start the pipeline: \(error.localizedDescription)"
        }
    }

    private func finished(status: Int32, signaled: Bool, stderr: String) {
        process = nil
        let wasStopping = state == .stopping
        animate(.smooth) { state = .idle }
        if status != 0 && !wasStopping && !signaled {
            let tail = stderr.split(separator: "\n").suffix(3).joined(separator: "\n")
            error = "The run ended with an error (exit \(status)). \(tail)"
        }
    }

    /// Sends SIGTERM to the pipeline, whether this app started it or not.
    func stop() {
        animate(.smooth) { state = .stopping }
        if let p = process { p.terminate(); return }
        if let pid = model?.runningRun?.pid, pid > 1 { kill(pid_t(pid), SIGTERM) }
        Task { try? await Task.sleep(for: .seconds(3)); if process == nil { withAnimation { state = .idle } } }
    }

    func runsChanged(_ runs: [Run]) {
        let running = runs.contains { $0.isRunning }
        if running && (state == .idle || state == .starting) { state = .running }
        else if !running && (state == .running || state == .stopping) && process == nil { state = .idle }
    }
}
