import Foundation
import SwiftUI
import GRDB

enum Screen: String, CaseIterable, Identifiable, Sendable {
    case today, todo, applications, runs, discovery, replies, emails, companies, stats, settings
    var id: String { rawValue }
    var title: String {
        switch self {
        case .today: "Today"; case .todo: "To-do"; case .applications: "Applications"; case .runs: "Runs"
        case .discovery: "Discovery"; case .replies: "Replies"; case .emails: "Emails sent"; case .companies: "Companies"
        case .stats: "Stats"; case .settings: "Settings"
        }
    }
    var symbol: String {
        switch self {
        case .today: "sun.max"; case .todo: "tray"; case .applications: "briefcase"; case .runs: "arrow.clockwise"
        case .discovery: "safari"; case .replies: "envelope"; case .emails: "paperplane"; case .companies: "building.2"
        case .stats: "chart.bar"; case .settings: "slider.horizontal.3"
        }
    }
}

enum Phase: Equatable {
    case loading
    case ready
    case failed(DBProblem)
}

struct Badges: Equatable, Sendable {
    var appsTotal = 0
    var repliesNew = 0
    var discoveryNew = 0
    var emailDrafts = 0
    var clearedToday = 0
    var oldestTodoAt: String?
}

struct Toast: Identifiable {
    enum Kind { case info, error }
    let id = UUID()
    var message: String
    var kind: Kind
    var actionTitle: String?
    var action: (@MainActor () -> Void)?
    /// Toasts with the same key replace each other instead of stacking (e.g. autosaved notes).
    var key: String? = nil
    var stamp = UUID()
}

struct FocusSession: Equatable {
    var queue: [String]
    var index = 0
    var cleared = 0
    var total: Int
    var current: String? { queue.indices.contains(index) ? queue[index] : nil }
}

@MainActor @Observable
final class AppModel {
    let settings = AppSettings()
    let network = NetworkMonitor()
    let exporter = Exporter()
    let schedule = ScheduleController()
    let runner = RunController()
    let notifier = Notifier()

    // Navigation
    var screen: Screen = .today
    var selectedTodoID: String?
    var selectedAppID: String?
    var focus: FocusSession?
    var search = ""
    var showRunSheet = false
    var showSkeletonDemo = false
    var selectedRunID: String?

    // Connection
    var phase: Phase = .loading
    var db: AppDatabase?
    @ObservationIgnored private var watcher: ChangeWatcher?
    @ObservationIgnored private var tasks: [Task<Void, Never>] = []
    @ObservationIgnored private var retryTask: Task<Void, Never>?
    var pendingWrites = 0
    var openedIDs: Set<String> = []

    // Data
    var apps: [Application] = [] { didSet { recomputeTodos() } }
    var appsLoaded = false
    private(set) var todos: [Application] = []
    var questions: [String: [Question]] = [:]
    var runs: [Run] = []
    var runsLoaded = false
    var kv: [String: String] = [:]
    var badges = Badges()
    var recentReplies: [Reply] = []
    var repliesLoaded = false
    var now = Date() { didSet { recomputeTodos() } }

    var toasts: [Toast] = []
    var lastRefresh: Date?

    var paths: Paths { settings.paths }
    var online: Bool { network.isOnline && !network.simulatedOffline }
    var pool: DatabasePool? { db?.pool }
    var runningRun: Run? { runs.first { $0.isRunning } }
    var lastRun: Run? { runs.first { !$0.isRunning } }
    var todoCount: Int { todos.count }

    init() {
        if let s = UserDefaults.standard.string(forKey: "screen"), let sc = Screen(rawValue: s) { screen = sc }
        runner.model = self
        Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                self?.now = Date()
            }
        }
    }

    // MARK: Derived

    private func recomputeTodos() {
        let nowISO = Fmt.iso(now)
        todos = apps.filter { $0.isTodo && ($0.snoozedUntil == nil || $0.snoozedUntil! <= nowISO) }
            .sorted { ($0.todo.order, $1.statusUpdatedAt) < ($1.todo.order, $0.statusUpdatedAt) }
        if let sel = selectedTodoID, !todos.contains(where: { $0.id == sel }) { selectedTodoID = todos.first?.id }
    }

    func app(_ id: String?) -> Application? { id.flatMap { id in apps.first { $0.id == id } } }
    func kvValue<T: Decodable>(_ key: String, as: T.Type = T.self) -> T? {
        kv[key].flatMap { try? JSONDecoder().decode(T.self, from: Data($0.utf8)) }
    }
    func kvDict(_ key: String) -> [String: Any]? {
        kv[key].flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
    }

    // MARK: Connection

    func connect() async {
        retryTask?.cancel()
        tasks.forEach { $0.cancel() }
        tasks = []
        watcher?.stop()
        watcher = nil
        let path = paths.dbPath
        if db == nil { phase = .loading }
        do {
            let opened = try await Task.detached(priority: .userInitiated) { try AppDatabase.open(path: path) }.value
            db = opened
            animate(.smooth) { phase = .ready }
            startObservations(opened)
            watcher = ChangeWatcher(dbPath: path) { [weak self] in
                Task { @MainActor in await self?.nudge() }
            }
            notifier.configure(model: self)
        } catch {
            let problem = AppDatabase.problem(for: error)
            db = nil
            appsLoaded = false; runsLoaded = false
            animate(.smooth) { phase = .failed(problem) }
            scheduleRetry()
        }
    }

    private func scheduleRetry() {
        retryTask?.cancel()
        retryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            await self?.connect()
        }
    }

    /// Tells GRDB that another process changed the database.
    func nudge() async {
        guard let pool else { return }
        do { try await pool.write { db in try db.notifyChanges(in: .fullDatabase) } } catch { /* busy: the 5 s check will retry */ }
        lastRefresh = Date()
    }

    func reconnect() { Task { await connect() } }

    private func watch<T: Sendable>(_ observation: ValueObservation<ValueReducers.Fetch<T>>, in pool: DatabasePool,
                                    apply: @escaping @MainActor (T) -> Void) {
        tasks.append(Task { [weak self] in
            do {
                for try await value in observation.values(in: pool) {
                    guard let self else { return }
                    if self.pendingWrites > 0 { continue }
                    apply(value)
                }
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.db = nil
                animate(.smooth) { self.phase = .failed(DBProblem.classify(error)) }
                self.scheduleRetry()
            }
        })
    }

    private func startObservations(_ opened: AppDatabase) {
        let pool = opened.pool
        watch(ValueObservation.tracking { db in
            try Application.select(Application.listColumns).order(Column("status_updated_at").desc, Column("id").desc).fetchAll(db)
        }, in: pool) { [unowned self] v in
            animate(.smooth(duration: 0.35)) { self.apps = v }
            self.appsLoaded = true
        }
        watch(ValueObservation.tracking { db in
            try Question.fetchAll(db, sql: "SELECT q.* FROM questions q JOIN applications a ON a.id = q.application_id WHERE a.status IN ('needs_you','ready') ORDER BY q.id")
        }, in: pool) { [unowned self] v in
            self.questions = Dictionary(grouping: v, by: \.applicationId)
        }
        watch(ValueObservation.tracking { db in try Run.order(Column("started_at").desc).limit(300).fetchAll(db) }, in: pool) { [unowned self] v in
            animate(.smooth(duration: 0.3)) { self.runs = v }
            self.runsLoaded = true
            self.runner.runsChanged(v)
            self.notifier.runsChanged(v)
        }
        watch(ValueObservation.tracking { db -> [String: String] in
            Dictionary(uniqueKeysWithValues: try Row.fetchAll(db, sql: "SELECT key, value FROM kv").map { ($0["key"] as String, $0["value"] as String) })
        }, in: pool) { [unowned self] v in self.kv = v }
        watch(ValueObservation.tracking { db -> Badges in
            var b = Badges()
            b.appsTotal = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM applications") ?? 0
            b.repliesNew = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM replies WHERE seen = 0") ?? 0
            b.discoveryNew = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM discovery WHERE status = 'new'") ?? 0
            b.emailDrafts = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM emails WHERE status = 'draft'") ?? 0
            let start = Fmt.iso(Calendar.current.startOfDay(for: Date()))
            // Distinct applications cleared today that are still cleared (an undone item no longer counts).
            b.clearedToday = try Int.fetchOne(db, sql: """
                SELECT COUNT(DISTINCT e.application_id) FROM events e JOIN applications a ON a.id = e.application_id
                WHERE e.actor IN ('app','user') AND e.kind IN ('submitted','skipped') AND e.at >= ? AND a.status NOT IN ('needs_you','ready')
                """, arguments: [start]) ?? 0
            b.oldestTodoAt = try String.fetchOne(db, sql: "SELECT MIN(status_updated_at) FROM todo")
            return b
        }, in: pool) { [unowned self] v in animate(.smooth) { self.badges = v } }
        watch(ValueObservation.tracking { db in
            try Reply.order(Column("received_at").desc).limit(40).fetchAll(db)
        }, in: pool) { [unowned self] v in
            animate(.smooth(duration: 0.3)) { self.recentReplies = v }
            self.repliesLoaded = true
        }
    }

    // MARK: Writes

    /// Runs `write` in the background after applying `apply` optimistically. On failure `rollback` runs and a gentle
    /// inline error with Retry is shown.
    func commit(_ label: String, apply: @escaping @MainActor () -> Void, rollback: @escaping @MainActor () -> Void,
                affectsExport: Bool = true, write: @escaping @Sendable (Database) throws -> Void) {
        guard let pool else {
            toast("Can't \(label): the database isn't connected.", kind: .error)
            return
        }
        animate(.smooth(duration: 0.35)) { apply() }
        pendingWrites += 1
        Task { [weak self] in
            do {
                try await pool.write { db in try write(db) }
                guard let self else { return }
                self.pendingWrites -= 1
                if affectsExport { self.exporter.schedule(paths: self.paths) }
                // Observations skip values while writes are in flight; re-read once the last one lands so lists and
                // badges catch up with what the database actually holds.
                if self.pendingWrites == 0 { await self.nudge() }
            } catch {
                guard let self else { return }
                self.pendingWrites -= 1
                animate(.smooth) { rollback() }
                let msg = (error as? DatabaseError)?.message ?? error.localizedDescription
                self.toast("Couldn't \(label). \(msg)", kind: .error, actionTitle: "Retry") { [weak self] in
                    self?.commit(label, apply: apply, rollback: rollback, affectsExport: affectsExport, write: write)
                }
                await self.nudge()
            }
        }
    }

    func toast(_ message: String, kind: Toast.Kind = .info, key: String? = nil, actionTitle: String? = nil, action: (@MainActor () -> Void)? = nil) {
        let stamp = UUID()
        let id: UUID
        if let key, let i = toasts.firstIndex(where: { $0.key == key }) {
            animate(.snappy) {
                toasts[i].message = message; toasts[i].actionTitle = actionTitle; toasts[i].action = action; toasts[i].stamp = stamp
            }
            id = toasts[i].id
        } else {
            let t = Toast(message: message, kind: kind, actionTitle: actionTitle, action: action, key: key, stamp: stamp)
            animate(.snappy) { toasts.append(t) }
            id = t.id
        }
        Task { [weak self] in
            // A toast with Undo stays long enough to reach for it.
            try? await Task.sleep(for: .seconds(kind == .error ? 9 : (actionTitle != nil ? 8 : 5)))
            guard let self, self.toasts.first(where: { $0.id == id })?.stamp == stamp else { return }
            self.dismissToast(id)
        }
    }
    func dismissToast(_ id: UUID) { animate(.snappy) { toasts.removeAll { $0.id == id } } }

    // MARK: Navigation helpers

    func go(_ s: Screen) { animate(.smooth(duration: 0.3)) { screen = s } }
    func openApplication(_ id: String) {
        selectedAppID = id
        go(.applications)
    }
    func startFocus(from id: String? = nil) {
        let ids = todos.map(\.id)
        guard !ids.isEmpty else { return }
        var s = FocusSession(queue: ids, total: ids.count)
        if let id, let i = ids.firstIndex(of: id) { s.index = i }
        animate(.smooth(duration: 0.4)) { focus = s }
    }
    func endFocus() { animate(.smooth(duration: 0.4)) { focus = nil } }
}

extension AppModel {
    /// One-off read in the background.
    func read<T: Sendable>(_ body: @escaping @Sendable (Database) throws -> T) async -> T? {
        guard let pool else { return nil }
        return try? await pool.read(body)
    }
}
