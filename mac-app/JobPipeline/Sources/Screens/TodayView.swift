import SwiftUI

struct TodayView: View {
    @Environment(AppModel.self) private var model
    @FocusState private var focused: Bool

    var body: some View {
        let loading = !model.appsLoaded
        ScrollView {
            VStack(spacing: 16) {
                // Side by side when there's room; stacked in a small window instead of squeezing the hero.
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 16) {
                        HeroCard(loading: loading).frame(minWidth: 460, idealWidth: 520, maxWidth: .infinity)
                        runCards.frame(width: 380)
                    }
                    VStack(spacing: 16) {
                        HeroCard(loading: loading)
                        runCards
                    }
                }
                RepliesCard(loading: !model.repliesLoaded)
                HealthStrip()
            }
            .padding(20)
        }
        .navigationSubtitle(Fmt.longDay(model.now))
        .scrollContentBackground(.hidden)
        // F starts Focus mode, as the hint on the button says. A key press handler (not a shortcut) so typing
        // an "f" in the search field never triggers it.
        .focusable().focused($focused).focusEffectDisabled()
        .onKeyPress("f") {
            guard model.todoCount > 0 else { return .ignored }
            model.startFocus(); return .handled
        }
        .task { if model.search.isEmpty { try? await Task.sleep(for: .milliseconds(60)); focused = true } }
    }

    @ViewBuilder private var runCards: some View {
        VStack(spacing: 16) {
            if let run = model.runningRun { RunningCard(run: run) } else { LastRunCard(loading: !model.runsLoaded) }
            NextRunCard()
        }
    }
}

// MARK: Hero

struct HeroCard: View {
    @Environment(AppModel.self) private var model
    var loading: Bool
    var body: some View {
        let count = model.todoCount
        let cleared = model.badges.clearedToday
        let total = count + cleared
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 28) {
                ZStack {
                    ProgressRing(progress: loading ? 0.25 : (total == 0 ? 1 : Double(cleared) / Double(total)), lineWidth: 11, tint: count == 0 && !loading ? Theme.ok : Theme.sel)
                    if count == 0 && !loading {
                        Image(systemName: "checkmark").font(.system(size: 46, weight: .semibold)).foregroundStyle(Theme.ok)
                            .symbolEffect(.bounce, value: count)
                            .transition(.scale.combined(with: .opacity))
                    } else {
                        VStack(spacing: 0) {
                            Text("\(count)").font(.system(size: 54, weight: .bold, design: .rounded)).monospacedDigit()
                                .contentTransition(.numericText(value: Double(count)))
                            Text("to do").font(.system(size: 13)).foregroundStyle(Theme.fg2)
                        }
                    }
                }
                .frame(width: 130, height: 130)
                .animation(Motion.a(.smooth), value: count)
                VStack(alignment: .leading, spacing: 8) {
                    Text(count == 0 ? "All clear" : (count == 1 ? "1 thing needs you" : "\(count) things need you"))
                        .font(.system(size: 30, weight: .bold)).contentTransition(.numericText(value: Double(count)))
                    Text(subtitle(count: count, cleared: cleared)).font(.system(size: 14)).foregroundStyle(Theme.fg2).fixedSize(horizontal: false, vertical: true)
                }
                .animation(Motion.a(.smooth), value: count)
                Spacer(minLength: 0)
            }
            .skeleton(loading)

            Grid(horizontalSpacing: 10, verticalSpacing: 10) {
                GridRow { tile(.humanCheck); tile(.signIn); tile(.question) }
                GridRow { tile(.emailApprove); tile(.applyByHand); tile(.checkWentThrough) }
            }
            .skeleton(loading)

            HStack(spacing: 10) {
                Button { model.startFocus() } label: {
                    HStack(spacing: 8) { Text("Start working through to-dos"); Kbd(text: "F", onPrimary: true) }
                }
                .buttonStyle(.primaryLarge).disabled(count == 0)
                Button("Open To-do") { model.go(.todo) }.buttonStyle(.soft).controlSize(.large)
            }
            .opacity(loading ? 0.4 : 1)
        }
        .padding(24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }

    private func subtitle(count: Int, cleared: Int) -> String {
        if count == 0 { return cleared > 0 ? "You cleared \(cleared) today. Nothing else needs you right now." : "Nothing needs you right now. Next run \(model.schedule.nextRunText())." }
        var parts: [String] = []
        if cleared > 0 { parts.append("\(cleared) cleared since this morning") }
        if let old = model.badges.oldestTodoAt, let d = Fmt.date(old) {
            let days = Int(model.now.timeIntervalSince(d) / 86400)
            if days >= 1 { parts.append("the oldest has waited \(days) \(days == 1 ? "day" : "days")") }
        }
        guard !parts.isEmpty else { return "Everything the pipeline couldn't finish by itself is here." }
        let s = parts.joined(separator: " · ")
        return s.prefix(1).uppercased() + s.dropFirst()
    }

    private func tile(_ kind: TodoKind) -> some View {
        let n = model.todos.filter { $0.todo == kind }.count
        return Button { model.go(.todo) } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(n)").font(.system(size: 24, weight: .bold, design: .rounded)).monospacedDigit().contentTransition(.numericText(value: Double(n)))
                Text(kind.tileTitle).font(.system(size: 12.5)).foregroundStyle(Theme.fg2)
            }
            .padding(14).frame(maxWidth: .infinity, alignment: .leading).tile()
            .opacity(n == 0 ? 0.55 : 1)
            .animation(Motion.a(.smooth), value: n)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(n) \(kind.tileTitle)")
    }
}

// MARK: Last run

struct LastRunCard: View {
    @Environment(AppModel.self) private var model
    var loading: Bool
    var body: some View {
        let run = model.lastRun ?? Run.placeholder(0)
        let c = run.countsValue
        VStack(alignment: .leading, spacing: 10) {
            HStack { SectionLabel("Last run"); Spacer(); if model.lastRun != nil { LinkButton(title: "View run") { model.selectedRunID = run.id; model.go(.runs) } } }
            if model.lastRun == nil && !loading {
                EmptyState(symbol: "clock.arrow.circlepath", title: "No runs yet", message: "The first nightly run will show up here. You can also start one now.",
                           actionTitle: "Run now…") { model.showRunSheet = true }
                    .frame(height: 170)
            } else {
                Text(runTitle(run)).font(.system(size: 16, weight: .semibold))
                Text(runSub(run)).font(.system(size: 12.5)).foregroundStyle(Theme.fg2)
                if run.status == "failed" {
                    Banner(kind: .error, symbol: "xmark.octagon", title: "The run failed", message: run.error)
                } else {
                    FunnelLine(c: c)
                    OutcomeBar(c: c)
                    HStack(spacing: 14) {
                        Text("\(c.submitted) submitted").foregroundStyle(Theme.ok)
                        Text("\(c.queued) queued for you").foregroundStyle(Theme.warn)
                        if c.errors > 0 { Text("\(c.errors) \(c.errors == 1 ? "error" : "errors")").foregroundStyle(Theme.err) }
                    }
                    .font(.system(size: 12.5, weight: .semibold))
                    Text("\(c.skipped) skipped at screening").font(.system(size: 12.5)).foregroundStyle(Theme.fg2)
                }
            }
        }
        .padding(20).frame(maxWidth: .infinity, alignment: .leading).card()
        .skeleton(loading)
    }
    private func runTitle(_ r: Run) -> String {
        guard let s = r.started else { return "" }
        let day = Calendar.current.isDateInToday(s) ? "Today" : Calendar.current.isDateInYesterday(s) ? "Yesterday" : Fmt.dayMonth(s)
        return "\(day), \(Fmt.time(s))" + (r.ended.map { " – \(Fmt.time($0))" } ?? "")
    }
    private func runSub(_ r: Run) -> String {
        [r.isLive ? "Live run" : "Dry run", r.triggerLabel.lowercased(), Fmt.duration(r.duration), r.composioCalls.map { $0 > 0 ? "\($0) Composio calls" : "" } ?? ""]
            .filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

struct FunnelLine: View {
    let c: RunCounts
    var body: some View {
        HStack(spacing: 5) {
            item(c.fetched, "fetched"); Text("›").foregroundStyle(Theme.fg2)
            item(c.new, "new"); Text("›").foregroundStyle(Theme.fg2)
            item(c.screened, "screened"); Text("›").foregroundStyle(Theme.fg2)
            item(c.accepted, "accepted")
        }
        .font(.system(size: 13)).lineLimit(1).minimumScaleFactor(0.8)
    }
    private func item(_ n: Int, _ s: String) -> some View {
        HStack(spacing: 3) { Text("\(n)").fontWeight(.bold).monospacedDigit(); Text(s).foregroundStyle(Theme.fg2) }
    }
}

struct OutcomeBar: View {
    let c: RunCounts
    var body: some View {
        let total = max(1, c.submitted + c.queued + c.errors)
        GeometryReader { geo in
            HStack(spacing: 3) {
                seg(c.submitted, .green, total, geo.size.width)
                seg(c.queued, .orange, total, geo.size.width)
                seg(c.errors, .red, total, geo.size.width)
            }
        }
        .frame(height: 8)
        .animation(Motion.a(.smooth(duration: 0.6)), value: total)
    }
    @ViewBuilder private func seg(_ n: Int, _ color: Color, _ total: Int, _ w: CGFloat) -> some View {
        if n > 0 { Capsule().fill(color).frame(width: max(8, (w - 6) * CGFloat(n) / CGFloat(total))) }
    }
}

struct RunningCard: View {
    @Environment(AppModel.self) private var model
    let run: Run
    var body: some View {
        let p = run.progressValue
        VStack(alignment: .leading, spacing: 10) {
            HStack { SectionLabel("Running now"); Spacer(); LinkButton(title: "View run") { model.selectedRunID = run.id; model.go(.runs) } }
            HStack(spacing: 8) {
                Image(systemName: "arrow.triangle.2.circlepath").symbolEffect(.rotate, isActive: true).foregroundStyle(Theme.acc)
                Text(p?.label ?? "Starting…").font(.system(size: 16, weight: .semibold))
            }
            if let f = p?.fraction { ProgressView(value: f).tint(Theme.sel) } else { ProgressView().progressViewStyle(.linear).tint(Theme.sel) }
            Text([p?.step?.capitalized, p?.current].compactMap { $0 }.joined(separator: " · ")).font(.system(size: 12.5)).foregroundStyle(Theme.fg2).lineLimit(2)
            HStack {
                Text("\(run.isLive ? "Live" : "Dry") run · started \(Fmt.time(run.started ?? .now))").font(.system(size: 12)).foregroundStyle(Theme.fg2)
                Spacer()
                Button("Stop") { model.runner.stop() }.buttonStyle(.soft).controlSize(.small).disabled(model.runner.state == .stopping)
            }
        }
        .padding(20).frame(maxWidth: .infinity, alignment: .leading).card()
        .transition(.opacity.combined(with: .scale(scale: 0.98)))
    }
}

struct NextRunCard: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        let s = model.schedule
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                SectionLabel("Next run")
                Text(s.enabled ? "\(s.nextRunText().prefix(1).uppercased() + s.nextRunText().dropFirst())" : "Schedule is off").font(.system(size: 16, weight: .semibold))
                Text(s.enabled ? "\(s.countdown()) · \(s.live ? "live" : "dry run")" : "Nightly runs are paused").font(.system(size: 12.5)).foregroundStyle(Theme.fg2)
            }
            Spacer()
            Toggle("Schedule", isOn: Binding(get: { s.enabled }, set: { on in Task { await s.setEnabled(on, paths: model.paths) } }))
                .labelsHidden().toggleStyle(.switch).tint(.green).disabled(s.busy || !s.loaded)
        }
        .padding(20).card()
        .skeleton(!s.loaded)
        .overlay(alignment: .bottomLeading) {
            if let e = s.error { Text(e).font(.system(size: 11)).foregroundStyle(Theme.err).padding(.horizontal, 20).padding(.bottom, 4) }
        }
    }
}

// MARK: Replies

struct RepliesCard: View {
    @Environment(AppModel.self) private var model
    var loading: Bool
    var body: some View {
        let unseen = model.recentReplies.filter { !$0.seen }
        let items = loading ? (0..<3).map(Reply.placeholder) : Array(unseen.prefix(4))
        // The header count always agrees with the list under it (the badge can't be lower than what's shown).
        let newCount = loading ? 0 : max(model.badges.repliesNew, unseen.count)
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 4) {
                SectionLabel("New replies ·")
                Text("\(newCount)").font(.system(size: 11, weight: .semibold)).monospacedDigit().foregroundStyle(Theme.fg2)
                    .contentTransition(.numericText(value: Double(newCount)))
                    .animation(Motion.a(.smooth), value: newCount)
                Spacer(); LinkButton(title: "Open Replies") { model.go(.replies) }
            }
            if items.isEmpty {
                HStack(spacing: 10) {
                    Image(systemName: "tray").foregroundStyle(Theme.fg2)
                    Text("No new replies. Answers from companies show up here after the Gmail pass.").font(.system(size: 13)).foregroundStyle(Theme.fg2)
                }
                .padding(.vertical, 14)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { i, r in
                        if i > 0 { HRule() }
                        ReplyRow(reply: r, compact: true).padding(.vertical, 9)
                            .transition(.asymmetric(insertion: .opacity.combined(with: .move(edge: .top)), removal: .opacity.combined(with: .scale(scale: 0.96))))
                    }
                }
                .animation(Motion.a(.smooth), value: items.map(\.id))
            }
        }
        .padding(20).frame(maxWidth: .infinity, alignment: .leading).card()
        .skeleton(loading)
    }
}

// MARK: Health

struct HealthItem: Identifiable {
    enum Level { case ok, warn, bad, unknown }
    var id: String { title }
    var title: String
    var detail: String
    var level: Level
}

struct HealthStrip: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        let items = health()
        // Six cells: 3 × 2 when wide, 2 × 3 in a small window. Never an orphan row.
        ViewThatFits(in: .horizontal) {
            grid(items, columns: 3)
            grid(items, columns: 2)
        }
        .skeleton(model.kv.isEmpty && !model.appsLoaded)
    }

    private func grid(_ items: [HealthItem], columns: Int) -> some View {
        Grid(horizontalSpacing: 12, verticalSpacing: 12) {
            ForEach(Array(stride(from: 0, to: items.count, by: columns)), id: \.self) { start in
                GridRow {
                    ForEach(items[start..<min(start + columns, items.count)]) { cell($0) }
                }
            }
        }
    }

    private func cell(_ h: HealthItem) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: symbol(h.level)).font(.system(size: 16)).foregroundStyle(color(h.level)).symbolEffect(.bounce, value: h.level == .ok)
            VStack(alignment: .leading, spacing: 1) {
                Text(h.title).font(.system(size: 13, weight: .semibold))
                Text(h.detail).font(.system(size: 12)).foregroundStyle(h.level == .warn ? Theme.warn : h.level == .bad ? Theme.err : Theme.fg2).lineLimit(2)
            }
            Spacer(minLength: 0)
        }
        .padding(14).frame(minWidth: 240, idealWidth: 260, maxWidth: .infinity, minHeight: 64, alignment: .leading).card(radius: 16)
        .accessibilityElement(children: .combine)
    }
    private func symbol(_ l: HealthItem.Level) -> String {
        switch l { case .ok: "checkmark.circle"; case .warn: "exclamationmark.triangle"; case .bad: "xmark.circle"; case .unknown: "questionmark.circle" }
    }
    private func color(_ l: HealthItem.Level) -> Color {
        switch l { case .ok: Theme.ok; case .warn: Theme.warn; case .bad: Theme.err; case .unknown: Theme.fg2 }
    }

    func health() -> [HealthItem] {
        var out: [HealthItem] = []
        let ollama = model.kvDict("ollama")
        let running = ollama?["running"] as? Bool
        out.append(.init(title: "Ollama", detail: running == nil ? "Unknown" : (running! ? "Running" : "Not running"), level: running == nil ? .unknown : (running! ? .ok : .bad)))
        let models = (ollama?["models"] as? [String]) ?? []
        out.append(.init(title: "Models", detail: models.isEmpty ? "None reported" : models.joined(separator: " · "), level: models.isEmpty ? (ollama == nil ? .unknown : .warn) : .ok))
        if let q = model.kvDict("composio.quota"), let first = q.values.compactMap({ $0 as? [String: Any] }).first {
            let rem = (first["remaining"] as? Int) ?? 0, lim = (first["limit"] as? Int) ?? 100
            var d = "\(rem) of \(lim) left"
            if let r = first["resets_at"] as? String, let date = Fmt.day(r) { d += " · resets \(Fmt.dayMonth(date))" }
            out.append(.init(title: "Composio quota", detail: d, level: Double(rem) / Double(max(1, lim)) < 0.2 ? .warn : .ok))
        } else { out.append(.init(title: "Composio quota", detail: "Unknown", level: .unknown)) }
        let pf = model.kvDict("prefill_server")
        let pfRun = pf?["running"] as? Bool
        out.append(.init(title: "Prefill server", detail: pfRun == nil ? "Unknown" : (pfRun! ? "Running on port \((pf?["port"] as? Int) ?? 8765)" : "Not running"), level: pfRun == nil ? .unknown : (pfRun! ? .ok : .bad)))
        if let ext = model.kvDict("extension"), let ping = (ext["last_ping_at"] as? String).flatMap({ Fmt.date($0) }) {
            let fresh = model.now.timeIntervalSince(ping) < 1800
            out.append(.init(title: "Chrome extension", detail: fresh ? "Reachable" : "Last seen \(Fmt.agoText(ext["last_ping_at"] as? String))", level: fresh ? .ok : .warn))
        } else { out.append(.init(title: "Chrome extension", detail: "Not seen yet", level: .unknown)) }
        if let r = model.lastRun {
            let c = r.countsValue
            out.append(.init(title: "Last run", detail: r.status == "succeeded" ? "Succeeded" + (c.errors > 0 ? " · \(c.errors) \(c.errors == 1 ? "posting" : "postings") errored" : "") : r.status.capitalized,
                             level: r.status == "succeeded" ? (c.errors > 0 ? .warn : .ok) : .bad))
        } else { out.append(.init(title: "Last run", detail: "No runs yet", level: .unknown)) }
        return out
    }
}
