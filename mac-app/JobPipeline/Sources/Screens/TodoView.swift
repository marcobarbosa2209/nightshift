import SwiftUI

struct TodoView: View {
    @Environment(AppModel.self) private var model
    @State private var checked: Set<String> = []
    @State private var confirmBulkSkip = false
    @Namespace private var ns
    @FocusState private var listFocused: Bool

    private var filtered: [Application] {
        let q = model.search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return model.todos }
        return model.todos.filter { ($0.company + " " + $0.role + " " + ($0.todoReason ?? "")).lowercased().contains(q) }
    }
    private var groups: [(TodoKind, [Application])] {
        let f = filtered
        return TodoKind.allCases.compactMap { k in let items = f.filter { $0.todo == k }; return items.isEmpty ? nil : (k, items) }
    }

    var body: some View {
        let loading = !model.appsLoaded
        HStack(alignment: .top, spacing: 16) {
            listCard(loading: loading)
                .frame(minWidth: 300, idealWidth: 440, maxWidth: 480)
            detailCard(loading: loading)
        }
        .padding(20)
        .navigationSubtitle("\(model.todoCount) \(model.todoCount == 1 ? "item" : "items") · newest first, grouped by what you need to do")
        .onAppear { if model.selectedTodoID == nil { model.selectedTodoID = model.todos.first?.id } }
        .onChange(of: model.appsLoaded) { _, _ in if model.selectedTodoID == nil { model.selectedTodoID = model.todos.first?.id } }
        .onChange(of: model.todos.map(\.id)) { _, ids in checked.formIntersection(ids) }
        // Keep the detail pane on something the filter still shows.
        .onChange(of: filtered.map(\.id)) { _, ids in
            if let s = model.selectedTodoID, !ids.contains(s), let first = ids.first { model.selectedTodoID = first }
        }
    }

    // MARK: List

    @ViewBuilder private func listCard(loading: Bool) -> some View {
        VStack(spacing: 0) {
            if loading {
                ScrollView { VStack(spacing: 0) { ForEach(0..<7, id: \.self) { TodoRow(app: .placeholder($0), selected: false, checked: false, onCheck: {}).skeleton(true) } }.padding(12) }
            } else if model.todos.isEmpty {
                EmptyState(symbol: "checkmark.circle", title: "All clear", message: "Nothing needs you right now. New items show up after the next run — \(model.schedule.enabled ? "tonight at \(model.schedule.timeText)" : "start one whenever you like").",
                           tint: Theme.ok, actionTitle: "Run now…", action: { model.showRunSheet = true }, bounce: true)
            } else if filtered.isEmpty {
                EmptyState(symbol: "magnifyingglass", title: "No matches", message: "Nothing in your to-dos matches “\(model.search)”.", actionTitle: "Clear filters") { model.search = "" }
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0, pinnedViews: []) {
                            ForEach(groups, id: \.0) { kind, items in
                                SectionLabel("\(kind.groupTitle) · \(items.count)")
                                    .contentTransition(.numericText())
                                    .padding(.horizontal, 12).padding(.top, 14).padding(.bottom, 4)
                                ForEach(items) { a in
                                    TodoRow(app: a, selected: model.selectedTodoID == a.id, checked: checked.contains(a.id), onCheck: {
                                        animate(.snappy) { if checked.contains(a.id) { checked.remove(a.id) } else { checked.insert(a.id) } }
                                    }, ns: ns)
                                    .id(a.id)
                                    .onTapGesture { animate(.snappy(duration: 0.25)) { model.selectedTodoID = a.id }; listFocused = true }
                                    .accessibilityAction { animate(.snappy(duration: 0.25)) { model.selectedTodoID = a.id }; listFocused = true }
                                    .transition(.asymmetric(insertion: .opacity.combined(with: .move(edge: .top)),
                                                            removal: .opacity.combined(with: .move(edge: .leading)).combined(with: .scale(scale: 0.95))))
                                }
                            }
                            Text("↑↓ move · ⏎ open · ⌘⏎ mark submitted · S skip · F focus mode")
                                .font(.system(size: 11)).foregroundStyle(Theme.fg2).padding(14).padding(.bottom, checked.isEmpty ? 0 : 56)
                        }
                        .padding(8)
                        .animation(Motion.a(.smooth(duration: 0.35)), value: filtered.map(\.id))
                    }
                    .onChange(of: model.selectedTodoID) { _, id in if let id { withAnimation(Motion.a(.smooth)) { proxy.scrollTo(id) } } }
                }
                .focusable().focused($listFocused).focusEffectDisabled()
                // Arrow keys, S and F work as soon as the screen opens, without clicking a row first.
                .task { if model.search.isEmpty { try? await Task.sleep(for: .milliseconds(60)); listFocused = true } }
                .onKeyPress(.downArrow) { move(1); return .handled }
                .onKeyPress(.upArrow) { move(-1); return .handled }
                .onKeyPress(.return) { if let a = selected { open(a) }; return .handled }
                .onKeyPress("s") { if let a = selected { model.markSkipped([a.id]) }; return .handled }
                .onKeyPress("f") { model.startFocus(from: model.selectedTodoID); return .handled }
                .onKeyPress(.space) { if let a = selected, let p = model.paths.appFile(a, a.resumeFile) { Opener.openFile(p) }; return .handled }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .card()
        .overlay(alignment: .bottom) { if !checked.isEmpty { bulkBar.padding(.bottom, 12).transition(.move(edge: .bottom).combined(with: .opacity)) } }
        .animation(Motion.a(.smooth), value: checked.isEmpty)
        .confirmationDialog("Mark \(checked.count) as skipped?", isPresented: $confirmBulkSkip) {
            Button("Mark skipped", role: .destructive) { let ids = Array(checked); model.markSkipped(ids); animate { checked = [] } }
        } message: { Text("They leave your to-do list. You can undo right after.") }
    }

    private var selected: Application? { model.selectedTodoID.flatMap { id in model.todos.first { $0.id == id } } }

    private func move(_ d: Int) {
        let ids = groups.flatMap { $0.1.map(\.id) }
        guard !ids.isEmpty else { return }
        let i = model.selectedTodoID.flatMap { ids.firstIndex(of: $0) } ?? (d > 0 ? -1 : ids.count)
        animate(.snappy(duration: 0.22)) { model.selectedTodoID = ids[min(max(i + d, 0), ids.count - 1)] }
    }
    private func open(_ a: Application) {
        guard model.online else { model.toast("You're offline. Links open once you're back online.", kind: .error); return }
        Opener.open(a.applyUrl ?? a.postingUrl)
        animate { _ = model.openedIDs.insert(a.id) }
    }

    private var bulkBar: some View {
        HStack(spacing: 8) {
            Text("\(checked.count) selected").font(.system(size: 13, weight: .semibold)).contentTransition(.numericText(value: Double(checked.count)))
            Button("Mark skipped…") { confirmBulkSkip = true }.buttonStyle(.soft)
            Button("Snooze 1 day") { let ids = Array(checked); model.snoozeTomorrow(ids); animate { checked = [] } }.buttonStyle(.soft)
            Button { animate { checked = [] } } label: { Image(systemName: "xmark") }.buttonStyle(.plain).foregroundStyle(Theme.fg2).accessibilityLabel("Clear selection")
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .glassEffect(.regular, in: .capsule)
        .shadow(color: .black.opacity(0.12), radius: 10, y: 3)
    }

    // MARK: Detail

    @ViewBuilder private func detailCard(loading: Bool) -> some View {
        Group {
            if loading {
                TodoDetail(app: .placeholder(0)).skeleton(true)
            } else if let a = selected {
                TodoDetail(app: a).id(a.id)
                    .transition(.asymmetric(insertion: .opacity.combined(with: .offset(x: 12)), removal: .opacity))
            } else {
                EmptyState(symbol: "sidebar.right", title: model.todos.isEmpty ? "Nothing to do" : "Pick an item", message: model.todos.isEmpty ? "Cleared items stay in Applications." : "Select an item on the left to see what it needs.")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .card()
        .animation(Motion.a(.smooth(duration: 0.3)), value: model.selectedTodoID)
    }
}

// MARK: Row

struct TodoRow: View {
    @Environment(AppModel.self) private var model
    let app: Application
    var selected: Bool
    var checked: Bool
    var onCheck: () -> Void
    var ns: Namespace.ID? = nil

    var body: some View {
        let fgMain: Color = selected ? .white : Theme.fg
        let fgSub: Color = selected ? .white.opacity(0.85) : Theme.fg2
        HStack(spacing: 10) {
            Button(action: onCheck) {
                Image(systemName: checked ? "checkmark.square.fill" : "square").font(.system(size: 17))
                    .foregroundStyle(checked ? (selected ? .white : Theme.sel) : (selected ? .white.opacity(0.8) : Theme.fg2.opacity(0.7)))
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(.plain).accessibilityLabel(checked ? "Deselect" : "Select")
            Avatar(name: app.company, size: 36)
            VStack(alignment: .leading, spacing: 1) {
                Text(app.role).font(.system(size: 13, weight: .semibold)).foregroundStyle(fgMain).lineLimit(1)
                Text("\(app.company) · \(app.placeLine)").font(.system(size: 12)).foregroundStyle(fgSub).lineLimit(1)
                Text(app.todoReason ?? app.todo.explanation).font(.system(size: 12)).foregroundStyle(fgSub).lineLimit(1)
            }
            Spacer(minLength: 6)
            VStack(alignment: .trailing, spacing: 1) {
                Text(Fmt.age(app.statusUpdatedAt, now: model.now)).font(.system(size: 11.5)).foregroundStyle(fgSub)
                Text(app.sourceLabel).font(.system(size: 11.5)).foregroundStyle(fgSub).lineLimit(1)
                if let c = Fmt.closes(app.deadlineDate) { Text(c).font(.system(size: 11.5, weight: .bold)).foregroundStyle(selected ? .white : Theme.warn) }
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background {
            if selected {
                if let ns { RoundedRectangle(cornerRadius: 12).fill(Theme.sel).matchedGeometryEffect(id: "todo-sel", in: ns) }
                else { RoundedRectangle(cornerRadius: 12).fill(Theme.sel) }
            }
        }
        .contentShape(.rect(cornerRadius: 12))
        // One element per row; the default action selects it (set by the list), the checkbox is a named action.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(app.role), \(app.company), \(app.todoReason ?? app.todo.explanation)")
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(named: checked ? "Deselect" : "Select for bulk actions", onCheck)
    }
}

// MARK: Detail

struct TodoDetail: View {
    @Environment(AppModel.self) private var model
    let app: Application
    @State private var plan: PrefillPlan?
    @State private var showSubmit = false
    @State private var showSkip = false

    var body: some View {
        let kind = app.todo
        let opened = model.openedIDs.contains(app.id)
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .top, spacing: 14) {
                    Avatar(name: app.company, size: 52)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(app.role).font(.system(size: 22, weight: .bold)).fixedSize(horizontal: false, vertical: true)
                        Text("\(app.company) · \(app.placeLine)" + (app.board.map { " · via \($0)" } ?? "")).font(.system(size: 13.5)).foregroundStyle(Theme.fg2)
                        HStack(spacing: 6) {
                            StatusPill(kind: app.statusKind)
                            Pill(text: "Queued \(Fmt.agoText(app.statusUpdatedAt, now: model.now))")
                            if let c = Fmt.closes(app.deadlineDate) { Pill(text: c, fg: Theme.err, bg: Theme.errBg) }
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text(title(kind)).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Theme.warn)
                    // Once everything is answered, the pipeline's reason ("2 required questions have no saved answer") is stale.
                    Text(kind == .question && unansweredCount == 0
                         ? "Your answers are saved. The pipeline uses them on its next pass; open the application when you're ready."
                         : (app.todoReason.map { "\($0). \(kind.explanation)" } ?? kind.explanation))
                        .font(.system(size: 13.5)).fixedSize(horizontal: false, vertical: true)
                }
                .padding(16).frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.warnCardBg.opacity(0.9), in: .rect(cornerRadius: 16))

                if kind != .emailApprove {
                    // Wraps the status line under the button in a narrow pane; button labels never break mid-word.
                    FlowLayout(spacing: 14) {
                        Button { open() } label: {
                            HStack(spacing: 8) {
                                Text(opened ? "Opened" : kind.openLabel)
                                Image(systemName: opened ? "checkmark" : "arrow.up.right").contentTransition(.symbolEffect(.replace))
                            }
                            .fixedSize()
                        }
                        .buttonStyle(.primaryLarge).controlSize(.large).offlineDisabled(model.online)
                        if plan != nil { Label("Pre-fill ready · opens in your browser", systemImage: "checkmark.circle").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.ok).transition(.opacity) }
                        else if !model.online { Label("Offline: links are paused", systemImage: "wifi.slash").font(.system(size: 12.5)).foregroundStyle(Theme.warn) }
                    }
                    .animation(Motion.a(.smooth), value: plan != nil)
                }

                FlowLayout(spacing: 10) {
                    Button { showSubmit = true } label: { HStack(spacing: 6) { Text("Mark submitted…"); Text("⌘⏎").font(.system(size: 11)).foregroundStyle(Theme.fg2) }.fixedSize() }
                        .buttonStyle(.soft).keyboardShortcut(.return, modifiers: .command)
                        .popover(isPresented: $showSubmit, arrowEdge: .bottom) {
                            NotePopover(title: "Mark as submitted", placeholder: "Confirmation note (optional)", confirm: "Mark submitted") { model.markSubmitted([app.id], note: $0) }
                        }
                    Button { showSkip = true } label: { HStack(spacing: 6) { Text("Mark skipped…"); Text("S").font(.system(size: 11)).foregroundStyle(Theme.fg2) }.fixedSize() }
                        .buttonStyle(.soft)
                        .popover(isPresented: $showSkip, arrowEdge: .bottom) {
                            NotePopover(title: "Skip this one", placeholder: "Reason (optional)", confirm: "Mark skipped") { model.markSkipped([app.id], reason: $0) }
                        }
                    Menu {
                        Button("Later today (4 hours)") { model.snooze([app.id], until: .now.addingTimeInterval(4 * 3600)) }
                        Button("Tomorrow morning") { model.snoozeTomorrow([app.id]) }
                        Button("In 3 days") { model.snooze([app.id], until: .now.addingTimeInterval(3 * 86400)) }
                        Button("Next week") { model.snooze([app.id], until: .now.addingTimeInterval(7 * 86400)) }
                    } label: { Text("Snooze") }
                    .menuStyle(.borderlessButton).fixedSize().padding(.horizontal, 12).padding(.vertical, 6).background(Theme.fill, in: .capsule)
                }

                if kind == .question {
                    let qs = model.questions[app.id] ?? []
                    if qs.isEmpty { Text("No questions recorded yet.").font(.system(size: 13)).foregroundStyle(Theme.fg2) }
                    else { QuestionCard(app: app, questions: qs).id(qs.map(\.id)) }
                }
                if kind == .emailApprove { EmailApprovalCard(app: app) }
                if let plan, !plan.fields.isEmpty, kind != .emailApprove { DraftedAnswers(plan: plan) }

                FileChips(app: app)

                HStack {
                    Text(footer).font(.system(size: 12.5)).foregroundStyle(Theme.fg2).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button("Details") { model.openApplication(app.id) }.buttonStyle(.plain).foregroundStyle(Theme.acc).font(.system(size: 12.5, weight: .semibold))
                }
            }
            .padding(24)
        }
        .loadPlan(app.id, into: $plan)
    }

    private var unansweredCount: Int { model.questions[app.id]?.filter { $0.answer == nil }.count ?? 1 }

    private func title(_ k: TodoKind) -> String {
        switch k {
        case .question:
            let n = unansweredCount
            return n == 0 ? "All questions answered" : "\(n) \(n == 1 ? "question" : "questions") to answer"
        case .emailApprove: return "Email to approve"
        case .humanCheck: return "Human check"
        case .signIn: return "Sign-in required"
        case .applyByHand: return "Apply by hand"
        case .checkWentThrough: return "Check it went through"
        case .ready: return "Ready to submit"
        }
    }
    private var footer: String {
        var s = "Queued"
        if let run = model.runs.first(where: { $0.id == app.runId }), let d = run.started { s += " by the run of \(Fmt.dayMonth(d)), \(Fmt.time(d))" }
        if plan != nil { s += " · pre-fill plan saved" }
        return s
    }
    private func open() {
        Opener.open(app.applyUrl ?? app.postingUrl)
        animate { _ = model.openedIDs.insert(app.id) }
    }
}
