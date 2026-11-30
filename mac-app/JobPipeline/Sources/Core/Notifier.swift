import Foundation
import UserNotifications

@MainActor
final class Notifier {
    private weak var model: AppModel?
    private var authorized = false
    private var checkTask: Task<Void, Never>?
    private var enabled: Bool { ProcessInfo.processInfo.environment["JOBPIPELINE_NO_NOTIFY"] == nil && model?.settings.dbOverride == nil }

    func configure(model: AppModel) {
        self.model = model
        guard enabled, Bundle.main.bundleIdentifier != nil else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { [weak self] ok, _ in
            Task { @MainActor in self?.authorized = ok }
        }
    }

    func runsChanged(_ runs: [Run]) {
        checkTask?.cancel()
        checkTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            self?.check()
        }
    }

    private func check() {
        guard enabled, authorized, let model, model.settings.morningNotification, model.appsLoaded else { return }
        guard let run = model.runs.first(where: { $0.trigger == "schedule" }), !run.isRunning, let ended = run.ended,
              Date().timeIntervalSince(ended) < 14 * 3600 else { return }
        let key = "lastNotifiedRun"
        if UserDefaults.standard.string(forKey: key) == run.id { return }
        let todos = model.todoCount
        guard todos > 0 else { return }
        UserDefaults.standard.set(run.id, forKey: key)
        let interviews = model.recentReplies.filter { !$0.seen && ($0.category == "interview") }.count
        let c = UNMutableNotificationContent()
        c.title = "Job Pipeline"
        c.body = "\(todos) \(todos == 1 ? "to-do needs" : "to-dos need") you" + (interviews > 0 ? " · \(interviews) interview \(interviews == 1 ? "reply" : "replies")" : "")
        c.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "morning-\(run.id)", content: c, trigger: nil))
    }
}
