import Foundation
import Synchronization
import AppKit
import Network

struct ShellResult: Sendable {
    var status: Int32
    var out: String
    var err: String
    var ok: Bool { status == 0 }
}

private final class DataBox: Sendable {
    private let m = Mutex(Data())
    func append(_ d: Data) { m.withLock { $0.append(d) } }
    var text: String { m.withLock { String(decoding: $0, as: UTF8.self) } }
}

enum Shell {
    /// Runs a process and waits for it. Output is captured (capped by memory only for small outputs).
    static func run(_ exe: String, _ args: [String] = [], cwd: String? = nil, env: [String: String]? = nil) async -> ShellResult {
        await withCheckedContinuation { cont in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: exe)
            p.arguments = args
            if let cwd { p.currentDirectoryURL = URL(fileURLWithPath: cwd) }
            if let env { p.environment = ProcessInfo.processInfo.environment.merging(env) { $1 } }
            let out = Pipe(), err = Pipe()
            let ob = DataBox(), eb = DataBox()
            out.fileHandleForReading.readabilityHandler = { h in let d = h.availableData; if !d.isEmpty { ob.append(d) } }
            err.fileHandleForReading.readabilityHandler = { h in let d = h.availableData; if !d.isEmpty { eb.append(d) } }
            p.standardOutput = out
            p.standardError = err
            p.standardInput = FileHandle.nullDevice
            p.terminationHandler = { proc in
                out.fileHandleForReading.readabilityHandler = nil
                err.fileHandleForReading.readabilityHandler = nil
                cont.resume(returning: ShellResult(status: proc.terminationStatus, out: ob.text, err: eb.text))
            }
            do { try p.run() } catch {
                out.fileHandleForReading.readabilityHandler = nil
                err.fileHandleForReading.readabilityHandler = nil
                cont.resume(returning: ShellResult(status: -1, out: "", err: error.localizedDescription))
            }
        }
    }
}

enum Opener {
    static let chrome = "/Applications/Google Chrome.app"
    /// Opens in Chrome (so the pre-fill extension works), falling back to the default browser.
    static func open(_ urlString: String?) {
        guard let s = urlString, let url = URL(string: s) else { return }
        if FileManager.default.fileExists(atPath: chrome) {
            Task.detached { _ = await Shell.run("/usr/bin/open", ["-a", "Google Chrome", s]) }
        } else {
            NSWorkspace.shared.open(url)
        }
    }
    static func reveal(_ path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }
    static func openFolder(_ path: String) {
        NSWorkspace.shared.open(URL(fileURLWithPath: path))
    }
    static func openFile(_ path: String) { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }
}

@MainActor @Observable
final class NetworkMonitor {
    var isOnline = true
    /// Debug builds only: lets QA force the offline state from the Debug menu without turning Wi-Fi off.
    var simulatedOffline = ProcessInfo.processInfo.environment["JOBPIPELINE_SIMULATE_OFFLINE"] != nil
    private let monitor = NWPathMonitor()
    init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied
            Task { @MainActor in
                guard let self, self.isOnline != online else { return }
                self.isOnline = online
            }
        }
        monitor.start(queue: DispatchQueue(label: "jobpipeline.network"))
    }
    deinit { monitor.cancel() }
}
