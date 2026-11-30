import SwiftUI
import GRDB

struct RunsView: View {
    @Environment(AppModel.self) private var model
    @Namespace private var ns

    var body: some View {
        let loading = !model.runsLoaded
        let runs = model.runs
        HStack(alignment: .top, spacing: 16) {
            VStack(spacing: 0) {
                if loading {
                    VStack(spacing: 4) { ForEach(0..<6, id: \.self) { RunRow(run: .placeholder($0), selected: false) } }.padding(8).skeleton(true)
                    Spacer(minLength: 0)
                } else if runs.isEmpty {
                    EmptyState(symbol: "clock.arrow.circlepath", title: "No runs yet", message: "Nightly runs and runs you start show up here.", actionTitle: "Run now…") { model.showRunSheet = true }
                } else {
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(runs) { r in
                                RunRow(run: r, selected: selectedID == r.id, ns: ns)
                                    .onTapGesture { animate(.snappy(duration: 0.25)) { model.selectedRunID = r.id } }
                                    .accessibilityAction { animate(.snappy(duration: 0.25)) { model.selectedRunID = r.id } }
                                    .transition(.asymmetric(insertion: .opacity.combined(with: .move(edge: .top)), removal: .opacity))
                            }
                        }
                        .padding(8).animation(Motion.a(.smooth), value: runs.map(\.id))
                    }
                }
            }
            .frame(minWidth: 220, idealWidth: 270, maxWidth: 270).frame(maxHeight: .infinity).card()
            .layoutPriority(1)  // full 270 whenever there's room; shrinks only in a small window
            Group {
                if loading { RunDetailView(run: .placeholder(0)).skeleton(true) }
                else if let r = runs.first(where: { $0.id == selectedID }) { RunDetailView(run: r).id(r.id).transition(.opacity) }
                else { EmptyState(symbol: "sidebar.right", title: "Pick a run", message: "Select a run to see its sources, skips, errors and log.") }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(Motion.a(.smooth(duration: 0.3)), value: selectedID)
        }
        .padding(20)
        .navigationSubtitle("Nightly at \(model.schedule.timeText) · \(runs.count) runs so far")
        .onAppear { if model.selectedRunID == nil { model.selectedRunID = runs.first?.id } }
        .onChange(of: model.runsLoaded) { _, _ in if model.selectedRunID == nil { model.selectedRunID = model.runs.first?.id } }
    }
    private var selectedID: String? { model.selectedRunID ?? model.runs.first?.id }
}

struct RunRow: View {
    let run: Run
    var selected: Bool
    var ns: Namespace.ID?
    init(run: Run, selected: Bool, ns: Namespace.ID? = nil) { self.run = run; self.selected = selected; self.ns = ns }
    var body: some View {
        let c = run.countsValue
        let fg: Color = selected ? .white : Theme.fg
        let sub: Color = selected ? .white.opacity(0.85) : Theme.fg2
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(fg)
                Spacer()
                // On the blue selection the coloured pill loses contrast; show it white-on-translucent instead.
                if selected { Pill(text: statusText, fg: .white, bg: .white.opacity(0.22), size: 10.5) } else { statusPill }
            }
            Text([run.triggerLabel, run.isRunning ? "running" : Fmt.duration(run.duration), run.limitN.map { "limit \($0)" }].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")).font(.system(size: 12)).foregroundStyle(sub)
            Text(run.status == "failed" ? (run.error ?? "Failed") : run.isRunning ? (run.progressValue?.label ?? "Running…") : "\(c.submitted) \(run.isLive ? "sent" : "would send") · \(c.queued) queued" + (c.errors > 0 ? " · \(c.errors) error" : ""))
                .font(.system(size: 12)).foregroundStyle(sub).lineLimit(1)
        }
        .padding(.horizontal, 12).padding(.vertical, 9).frame(maxWidth: .infinity, alignment: .leading)
        .background { if selected { if let ns { RoundedRectangle(cornerRadius: 12).fill(Theme.sel).matchedGeometryEffect(id: "run-sel", in: ns) } else { RoundedRectangle(cornerRadius: 12).fill(Theme.sel) } } }
        .contentShape(.rect(cornerRadius: 12))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
    private var title: String { run.started.map { "\(Fmt.weekdayDayMonth($0)) · \(Fmt.time($0))" } ?? "Run" }
    private var statusText: String {
        if run.status == "failed" { return "Failed" }
        if run.isRunning { return "Running" }
        if run.status == "stopped" { return "Stopped" }
        return run.isLive ? "Live" : "Dry run"
    }
    @ViewBuilder private var statusPill: some View {
        if run.status == "failed" { Pill(text: "Failed", fg: Theme.err, bg: Theme.errBg, size: 10.5) }
        else if run.isRunning { Pill(text: "Running", fg: Theme.info, bg: Theme.infoBg, size: 10.5) }
        else if run.status == "stopped" { Pill(text: "Stopped", size: 10.5) }
        else if run.isLive { Pill(text: "Live", fg: Theme.ok, bg: Theme.okBg, size: 10.5) }
        else { Pill(text: "Dry run", fg: Theme.info, bg: Theme.infoBg, size: 10.5) }
    }
}

struct RunExtras: Sendable {
    var skipped: [(String, Int)] = []
    var errors: [AppEvent] = []
}

enum RunTab: Hashable { case overview, accepted, report }

struct RunDetailView: View {
    @Environment(AppModel.self) private var model
    let run: Run
    @State private var tab: RunTab = .overview
    @State private var extras: RunExtras?
    @State private var report: String?

    var body: some View {
        let c = run.countsValue
        let accepted = model.apps.filter { $0.runId == run.id && $0.screenDecision == "accept" }
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header(c)
                if run.isRunning { progress }
                if let e = run.error, run.status == "failed" { Banner(kind: .error, symbol: "xmark.octagon", title: "This run failed", message: e) }
                HStack {
                    LensPicker(items: [(RunTab.overview, "Overview"), (.accepted, "Accepted · \(accepted.count)"), (.report, "Morning report")], selection: $tab)
                    Spacer()
                }
                Group {
                    switch tab {
                    case .overview: overview(c)
                    case .accepted: acceptedList(accepted)
                    case .report: reportView
                    }
                }
                .id(tab).transition(.opacity.combined(with: .offset(y: 6)))
                LogViewer(run: run)
            }
            .padding(.bottom, 4)
        }
        .animation(Motion.a(.smooth(duration: 0.25)), value: tab)
        .task(id: run.id) { await observeExtras() }
        .task(id: run.id) { report = await FileText.read(model.paths.abs(run.reportPath)) }
    }

    // MARK: Header

    private func header(_ c: RunCounts) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(headline).font(.system(size: 24, weight: .bold)).lineLimit(2).minimumScaleFactor(0.85)
                    // Pills wrap instead of pushing the window wider than the screen.
                    FlowLayout(spacing: 6) {
                        Pill(text: run.isLive ? "Live" : "Dry run", fg: run.isLive ? Theme.ok : Theme.info, bg: run.isLive ? Theme.okBg : Theme.infoBg)
                        Pill(text: run.triggerLabel)
                        if let d = run.duration { Pill(text: Fmt.duration(d)) }
                        Pill(text: run.sourcesLabel)
                        if let n = run.composioCalls, n > 0 { Pill(text: "\(n) Composio calls") }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { finderButton; reportButton }
                    VStack(alignment: .trailing, spacing: 8) { finderButton; reportButton }
                }
            }
            if run.status != "failed" || run.counts != nil {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: 10)], spacing: 10) {
                    stat(c.fetched, "fetched"); stat(c.new, "new"); stat(c.droppedTotal > 0 ? c.droppedTotal : max(0, c.fetched - c.new), "dropped by rule or dedupe", dim: true)
                    stat(c.screened, "screened"); stat(c.accepted, "accepted"); stat(c.submitted, run.isLive ? "submitted" : "would submit", tint: Theme.ok)
                    stat(c.queued, "queued", tint: Theme.warn); stat(c.skipped, "skipped", dim: true)
                    if c.errors > 0 { stat(c.errors, c.errors == 1 ? "error" : "errors", tint: Theme.err) }
                    if c.emailed > 0 { stat(c.emailed, "emailed") }
                }
            }
        }
        .padding(22).frame(maxWidth: .infinity, alignment: .leading).card()
    }

    private var finderButton: some View {
        Button("Show in Finder") { if let p = model.paths.abs(run.logPath) { Opener.reveal(p) } }.buttonStyle(.soft).disabled(run.logPath == nil).fixedSize()
    }
    private var reportButton: some View {
        Button("Open report") { if let p = model.paths.abs(run.reportPath) { Opener.openFile(p) } }.buttonStyle(.soft).disabled(run.reportPath == nil).fixedSize()
    }

    private var headline: String {
        guard let s = run.started else { return "Run" }
        return "\(Fmt.longDayShort(s)) · \(Fmt.time(s))" + (run.ended.map { " – \(Fmt.time($0))" } ?? "")
    }

    private func stat(_ n: Int, _ label: String, tint: Color = Theme.fg, dim: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(n)").font(.system(size: 26, weight: .bold, design: .rounded)).monospacedDigit().foregroundStyle(dim ? Theme.fg2 : tint).contentTransition(.numericText(value: Double(n)))
            Text(label).font(.system(size: 12)).foregroundStyle(Theme.fg2).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(12).frame(maxWidth: .infinity, minHeight: 76, alignment: .topLeading).tile()
    }

    private var progress: some View {
        let p = run.progressValue
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: "arrow.triangle.2.circlepath").symbolEffect(.rotate, isActive: true).foregroundStyle(Theme.acc)
                Text(p?.label ?? "Running…").font(.system(size: 14, weight: .semibold))
                Spacer()
                Button("Stop") { model.runner.stop() }.buttonStyle(.soft).controlSize(.small).disabled(model.runner.state == .stopping)
            }
            if let f = p?.fraction { ProgressView(value: f).tint(Theme.sel) } else { ProgressView().progressViewStyle(.linear) }
            if let cur = p?.current { Text(cur).font(.system(size: 12)).foregroundStyle(Theme.fg2).lineLimit(1) }
        }
        .padding(16).card().transition(.opacity.combined(with: .scale(scale: 0.98)))
    }

    // MARK: Overview

    private func overview(_ c: RunCounts) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 16) {
                sourcesCard.frame(minWidth: 320, idealWidth: 380, maxWidth: .infinity)
                VStack(spacing: 16) { skippedCard(c); errorsCard }.frame(width: 340)
            }
            VStack(spacing: 16) { sourcesCard; skippedCard(c); errorsCard }
        }
    }

    private var sourcesCard: some View {
        let rows = run.sourcesDetailValue
        return VStack(alignment: .leading, spacing: 8) {
            SectionLabel("Sources")
            if rows.isEmpty { Text("No per-source breakdown was recorded for this run.").font(.system(size: 13)).foregroundStyle(Theme.fg2).padding(.vertical, 12) }
            else {
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 0) {
                    GridRow { Text("Source"); Text("Found").gridColumnAlignment(.trailing); Text("After prefilter").gridColumnAlignment(.trailing) }
                        .font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.fg2).padding(.vertical, 6)
                    ForEach(rows) { r in
                        Divider().gridCellColumns(3)
                        GridRow { Text(r.board ?? r.source ?? "").lineLimit(1); Text("\(r.found ?? 0)").monospacedDigit(); Text("\(r.afterPrefilter ?? 0)").monospacedDigit().fontWeight(.semibold) }
                            .font(.system(size: 13)).padding(.vertical, 8)
                    }
                    Divider().gridCellColumns(3)
                    GridRow { Text("Total").fontWeight(.bold); Text("\(rows.reduce(0) { $0 + ($1.found ?? 0) })").monospacedDigit().fontWeight(.bold); Text("\(rows.reduce(0) { $0 + ($1.afterPrefilter ?? 0) })").monospacedDigit().fontWeight(.bold) }
                        .font(.system(size: 13)).padding(.vertical, 8)
                }
            }
        }
        .padding(20).frame(maxWidth: .infinity, alignment: .leading).card()
    }

    private func skippedCard(_ c: RunCounts) -> some View {
        var reasons = extras?.skipped ?? []
        if reasons.isEmpty { reasons = c.dropped.sorted { $0.value > $1.value }.map { ($0.key, $0.value) } }
        let mx = max(1, reasons.map(\.1).max() ?? 1)
        return VStack(alignment: .leading, spacing: 10) {
            SectionLabel("Skipped at screening · \(c.skipped)")
            if extras == nil { Text("Placeholder reason text here").skeleton(true) }
            else if reasons.isEmpty { Text("No skip reasons recorded.").font(.system(size: 13)).foregroundStyle(Theme.fg2) }
            ForEach(reasons.prefix(8), id: \.0) { r in
                HStack(spacing: 10) {
                    Text(r.0).font(.system(size: 13)).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                    Capsule().fill(Theme.track).frame(width: 80, height: 5).overlay(alignment: .leading) { Capsule().fill(Theme.mute).frame(width: 80 * CGFloat(r.1) / CGFloat(mx), height: 5) }
                    Text("\(r.1)").font(.system(size: 13, weight: .semibold)).monospacedDigit().fixedSize().frame(minWidth: 30, alignment: .trailing)
                }
            }
        }
        .padding(20).frame(maxWidth: .infinity, alignment: .leading).card()
    }

    private var errorsCard: some View {
        let errs = extras?.errors ?? []
        return Group {
            if !errs.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    SectionLabel("Errors · \(errs.count)").foregroundStyle(Theme.err)
                    ForEach(errs) { e in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(e.title).font(.system(size: 13.5, weight: .semibold))
                            if let d = e.detail { Text(d).font(.system(size: 13)).foregroundStyle(Theme.fg2) }
                            if let tb = traceback(e) {
                                DisclosureGroup("Traceback") { Text(tb).font(.system(size: 11, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 4) }
                                    .font(.system(size: 13)).padding(10).background(Theme.inset, in: .rect(cornerRadius: 10))
                            }
                        }
                    }
                }
                .padding(20).frame(maxWidth: .infinity, alignment: .leading).card()
            }
        }
    }
    private func traceback(_ e: AppEvent) -> String? {
        guard let d = e.data, let o = try? JSONSerialization.jsonObject(with: Data(d.utf8)) as? [String: Any] else { return nil }
        return o["traceback"] as? String
    }

    private func acceptedList(_ apps: [Application]) -> some View {
        VStack(spacing: 0) {
            if apps.isEmpty { EmptyState(symbol: "tray", title: "Nothing accepted", message: "No postings passed screening in this run.").frame(height: 200) }
            ForEach(Array(apps.enumerated()), id: \.element.id) { i, a in
                if i > 0 { HRule() }
                Button { model.openApplication(a.id) } label: {
                    HStack(spacing: 12) {
                        Avatar(name: a.company, size: 30)
                        VStack(alignment: .leading, spacing: 1) { Text(a.role).font(.system(size: 13, weight: .semibold)); Text("\(a.company) · \(a.placeLine)").font(.system(size: 12)).foregroundStyle(Theme.fg2) }
                        Spacer(); StatusPill(kind: a.statusKind); Image(systemName: "chevron.right").font(.system(size: 11)).foregroundStyle(Theme.fg2)
                    }.padding(.vertical, 9).contentShape(.rect)
                }.buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 8).card()
    }

    private var reportView: some View {
        Group {
            if let report { MarkdownLite(text: report).padding(22) }
            else if run.reportPath == nil { EmptyState(symbol: "doc.text", title: "No report yet", message: "The morning report is written at the end of a run.").frame(height: 200) }
            else { EmptyState(symbol: "doc.questionmark", title: "Report not found", message: run.reportPath ?? "").frame(height: 200) }
        }
        .frame(maxWidth: .infinity, alignment: .leading).card()
    }

    private func observeExtras() async {
        extras = nil
        guard let pool = model.pool else { return }
        let id = run.id
        let obs = ValueObservation.tracking { db -> RunExtras in
            var x = RunExtras()
            var counts: [String: Int] = [:]
            for r in try Row.fetchAll(db, sql: "SELECT screen_reason AS r, COUNT(*) AS n FROM applications WHERE run_id = ? AND screen_decision = 'skip' AND screen_reason IS NOT NULL GROUP BY 1", arguments: [id]) { counts[r["r"] as String, default: 0] += r["n"] as Int }
            for r in try Row.fetchAll(db, sql: "SELECT COALESCE(detail, title) AS r, COUNT(*) AS n FROM events WHERE run_id = ? AND kind = 'skipped' AND application_id IS NULL GROUP BY 1", arguments: [id]) { counts[r["r"] as String, default: 0] += r["n"] as Int }
            x.skipped = counts.sorted { $0.value > $1.value }.map { ($0.key, $0.value) }
            x.errors = try AppEvent.filter(Column("run_id") == id && Column("kind") == "error").order(Column("at")).fetchAll(db)
            return x
        }
        do { for try await v in obs.values(in: pool) { animate { extras = v } } } catch {}
    }
}

extension Fmt {
    static func longDayShort(_ d: Date) -> String { d.formatted(Date.FormatStyle(locale: Locale(identifier: "en_GB")).weekday(.wide).day().month(.abbreviated)) }
}

// MARK: Log viewer

struct LogLine: Identifiable, Sendable, Hashable {
    let id: Int
    var time: String
    var level: String
    var text: String
}

final class LogWatcher: @unchecked Sendable {
    // Safety invariant: `source` is only touched on `queue`.
    private let queue = DispatchQueue(label: "jobpipeline.log")
    private var source: DispatchSourceFileSystemObject?
    private var pending = false
    init(path: String, onChange: @escaping @Sendable () -> Void) {
        queue.async { [self] in
            let fd = open(path, O_EVTONLY)
            guard fd >= 0 else { return }
            let s = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .extend], queue: queue)
            s.setEventHandler { [self] in
                guard !pending else { return }
                pending = true
                queue.asyncAfter(deadline: .now() + 0.3) { [self] in pending = false; onChange() }
            }
            s.setCancelHandler { close(fd) }
            s.resume()
            source = s
        }
    }
    func stop() { queue.async { [self] in source?.cancel(); source = nil } }
}

struct LogViewer: View {
    @Environment(AppModel.self) private var model
    let run: Run
    @State private var lines: [LogLine]?
    @State private var wholeDay = false
    @State private var level = "all"
    @State private var filter = ""
    @State private var follow = false
    @State private var watcher: LogWatcher?
    @State private var missing = false

    private var shown: [LogLine] {
        (lines ?? []).filter { l in
            (level == "all" || (level == "info" && l.level == "INFO") || (level == "warn" && l.level.hasPrefix("WARN")) || (level == "error" && (l.level == "ERROR" || l.level == "CRITICAL"))) &&
            (filter.isEmpty || l.text.localizedCaseInsensitiveContains(filter))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    logTitle
                    Spacer(minLength: 8)
                    logControls
                }
                VStack(alignment: .leading, spacing: 10) {
                    logTitle
                    FlowLayout(spacing: 10) { logControls }
                }
            }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        // Check "missing" first: a run without a log file used to keep the loading skeleton forever.
                        if missing { Text("No log file for this run yet.").font(.system(size: 12.5)).foregroundStyle(Theme.fg2).padding(12) }
                        else if lines == nil { ForEach(0..<8, id: \.self) { _ in logRow(LogLine(id: 0, time: "00:00:00", level: "INFO", text: "placeholder log line that shows while loading")).skeleton(true) } }
                        else if shown.isEmpty { Text(filter.isEmpty && level == "all" ? "The log is empty." : "No lines match this filter.").font(.system(size: 12.5)).foregroundStyle(Theme.fg2).padding(12) }
                        ForEach(shown) { logRow($0).id($0.id) }
                    }
                    .padding(8)
                }
                .frame(height: 300)
                .background(Theme.inset, in: .rect(cornerRadius: 12))
                .onChange(of: shown.last?.id) { _, id in if follow, let id { proxy.scrollTo(id, anchor: .bottom) } }
                .onChange(of: follow) { _, f in if f, let id = shown.last?.id { proxy.scrollTo(id, anchor: .bottom) } }
            }
            if wholeDay { Text("This run's own lines weren't found, so the whole day's log is shown.").font(.system(size: 11.5)).foregroundStyle(Theme.fg2) }
        }
        .padding(20).card()
        .task(id: run.id) { await load() }
        .task(id: run.isRunning || follow) { arm() }
        .onDisappear { watcher?.stop() }
    }

    private var logTitle: some View {
        Text("Log · \(logPathText)").font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.middle)
    }
    @ViewBuilder private var logControls: some View {
        LensPicker(items: [("all", "All"), ("info", "Info"), ("warn", "Warnings"), ("error", "Errors")], selection: $level, compact: true)
        HStack(spacing: 6) { Image(systemName: "magnifyingglass").foregroundStyle(Theme.fg2); TextField("Filter", text: $filter).textFieldStyle(.plain).frame(width: 110) }
            .padding(.horizontal, 10).padding(.vertical, 5).background(Theme.fill, in: .capsule)
        Toggle("Follow live", isOn: $follow).toggleStyle(.checkbox).font(.system(size: 12.5)).fixedSize()
    }

    private func logRow(_ l: LogLine) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(l.time).foregroundStyle(Theme.fg2)
            Text(l.level).foregroundStyle(color(l.level)).fontWeight(.bold).frame(width: 46, alignment: .leading)
            Text(l.text).foregroundStyle(Theme.fg).textSelection(.enabled)
            Spacer(minLength: 0)
        }
        .font(.system(size: 11.5, design: .monospaced)).padding(.vertical, 1.5).padding(.horizontal, 6)
        .background(l.level == "ERROR" ? Theme.errBg : .clear, in: .rect(cornerRadius: 4))
    }
    private func color(_ l: String) -> Color { l == "ERROR" || l == "CRITICAL" ? Theme.err : l.hasPrefix("WARN") ? Theme.warn : Theme.info }

    private var logPath: String {
        if let p = model.paths.abs(run.logPath) { return p }
        let day = (run.started ?? .now).formatted(.iso8601.year().month().day().dateSeparator(.dash))
        return model.paths.logsDir + "/\(day).log"
    }
    private var logPathText: String { "logs/" + (logPath as NSString).lastPathComponent }

    private func arm() {
        watcher?.stop(); watcher = nil
        guard run.isRunning || follow else { return }
        watcher = LogWatcher(path: logPath) { Task { @MainActor in await load(silent: true) } }
    }

    private func load(silent: Bool = false) async {
        let path = logPath
        let start = run.started, end = run.ended
        let result = await Task.detached { LogParser.parse(path: path, start: start, end: end, openEnded: end == nil) }.value
        if !silent { lines = nil; missing = false }
        animate(.smooth(duration: 0.2)) { lines = result?.lines; wholeDay = result?.wholeDay ?? false; missing = result == nil }
    }
}

enum LogParser {
    struct Result: Sendable { var lines: [LogLine]; var wholeDay: Bool }
    static func parse(path: String, start: Date?, end: Date?, openEnded: Bool) -> Result? {
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        let text = String(decoding: data, as: UTF8.self)
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm:ss"; f.locale = Locale(identifier: "en_US_POSIX")
        let lo = start.map { f.string(from: $0.addingTimeInterval(-2)) }
        let hi = end.map { f.string(from: $0.addingTimeInterval(5)) }
        var all: [LogLine] = []
        var stamps: [String] = []
        for (i, raw) in text.split(separator: "\n", omittingEmptySubsequences: true).enumerated() {
            let s = String(raw)
            if s.count > 24, s.dropFirst(4).first == "-", s.dropFirst(10).first == " " {
                let stamp = String(s.prefix(19))
                let rest = s.dropFirst(24)
                let parts = rest.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
                let level = parts.first.map(String.init) ?? "INFO"
                let msg = parts.count > 1 ? String(parts[1]) : ""
                all.append(LogLine(id: i, time: String(s.dropFirst(11).prefix(8)), level: level, text: msg)); stamps.append(stamp)
            } else if var last = all.popLast() {
                last.text += "\n" + s; all.append(last)
            }
        }
        var picked: [LogLine] = []
        for (l, st) in zip(all, stamps) {
            if let lo, st < lo { continue }
            if let hi, !openEnded, st > hi { continue }
            picked.append(l)
        }
        if picked.isEmpty { return Result(lines: all, wholeDay: true) }
        return Result(lines: picked, wholeDay: false)
    }
}
