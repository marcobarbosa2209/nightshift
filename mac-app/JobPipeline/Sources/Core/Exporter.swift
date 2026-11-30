import Foundation
import SwiftUI

/// Debounced `jobsdb.py export-xlsx` after app edits. Tolerates the CLI not existing yet.
@MainActor @Observable
final class Exporter {
    enum State: Equatable { case idle, scheduled, running, unavailable, failed(String) }
    var state: State = .idle
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var lastPaths: Paths?

    func schedule(paths: Paths) {
        lastPaths = paths
        task?.cancel()
        animate(.smooth) { state = .scheduled }
        task = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            await self?.runNow(paths: paths)
        }
    }

    func retry() { if let p = lastPaths { task?.cancel(); Task { await runNow(paths: p) } } }

    private func runNow(paths: Paths) async {
        let fm = FileManager.default
        guard fm.fileExists(atPath: paths.python), fm.fileExists(atPath: paths.jobsdb) else {
            animate(.smooth) { state = .unavailable }
            return
        }
        animate(.smooth) { state = .running }
        let r = await Shell.run(paths.python, [paths.jobsdb, "export-xlsx"], cwd: paths.root)
        animate(.smooth) {
            state = r.ok ? .idle : .failed(String((r.err.isEmpty ? r.out : r.err).suffix(300)).trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }
}
