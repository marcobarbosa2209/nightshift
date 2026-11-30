import SwiftUI

enum AppPreset: String, CaseIterable, Identifiable {
    case all, waiting, interviews, week, iefp
    var id: String { rawValue }
    var title: String { switch self { case .all: "All"; case .waiting: "Waiting on me"; case .interviews: "Interviews"; case .week: "This week"; case .iefp: "IEFP" } }
}

struct AppFilters: Equatable {
    var preset: AppPreset = .all
    var statuses: Set<String> = []
    var types: Set<String> = []
    var sources: Set<String> = []
    var cities: Set<String> = []
    var modes: Set<String> = []
    var days: Int = 0            // 0 = any
    var hasReply = false
    var hasInterview = false
    var deadlineSoon = false
    var isDefault: Bool { self == AppFilters() }
    var activeCount: Int {
        [!statuses.isEmpty, !types.isEmpty, !sources.isEmpty, !cities.isEmpty, !modes.isEmpty, days > 0, hasReply, hasInterview, deadlineSoon].filter { $0 }.count
    }
}

struct ApplicationsView: View {
    @Environment(AppModel.self) private var model
    @State private var filters = AppFilters()
    @State private var sortOrder = [KeyPathComparator(\Application.statusUpdatedAt, order: .reverse)]
    @State private var columns = TableColumnCustomization<Application>()
    @Namespace private var ns

    private func matches(_ a: Application, now: Date, replyIDs: Set<String>) -> Bool {
        switch filters.preset {
        case .all: break
        case .waiting: if !a.isTodo { return false }
        case .interviews: if !(a.status == "interview" || a.status == "assessment") { return false }
        case .week: if (a.statusDate ?? .distantPast) < now.addingTimeInterval(-7 * 86400) { return false }
        case .iefp: if a.type != "iefp_internship" { return false }
        }
        if !filters.statuses.isEmpty && !filters.statuses.contains(a.status) { return false }
        if !filters.types.isEmpty && !filters.types.contains(a.type) { return false }
        if !filters.sources.isEmpty && !filters.sources.contains(a.sourceLabel) { return false }
        if !filters.cities.isEmpty && !filters.cities.contains(a.city ?? "") { return false }
        if !filters.modes.isEmpty && !filters.modes.contains(a.workMode ?? "") { return false }
        if filters.days > 0 && (a.createdDate ?? .distantPast) < now.addingTimeInterval(-Double(filters.days) * 86400) { return false }
        if filters.hasReply && !replyIDs.contains(a.id) { return false }
        if filters.hasInterview && a.interviewAt == nil { return false }
        if filters.deadlineSoon { guard let d = Fmt.daysUntil(a.deadlineDate, now: now), d >= 0, d <= 7 else { return false } }
        return true
    }

    private var rows: [Application] {
        let q = model.search.trimmingCharacters(in: .whitespaces).lowercased()
        let replyIDs = Set(model.recentReplies.compactMap(\.applicationId))
        let now = model.now
        return model.apps.filter { a in
            matches(a, now: now, replyIDs: replyIDs) && (q.isEmpty || (a.company + " " + a.role + " " + (a.notes ?? "")).lowercased().contains(q))
        }.sorted(using: sortOrder)
    }

    var body: some View {
        let loading = !model.appsLoaded
        let shown = rows
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                LensPicker(items: AppPreset.allCases.map { ($0, $0.title) }, selection: $filters.preset, compact: true)
                Spacer()
            }
            filterBar
            ZStack {
                if loading { skeletonRows }
                else if model.apps.isEmpty {
                    EmptyState(symbol: "briefcase", title: "No applications yet", message: "Everything the pipeline finds, applies to or skips shows up here after its first run.", actionTitle: "Run now…") { model.showRunSheet = true }
                } else if shown.isEmpty {
                    EmptyState(symbol: "line.3.horizontal.decrease.circle", title: "No matches", message: "No applications match these filters.", actionTitle: "Clear filters") { animate { filters = AppFilters(); model.search = "" } }
                } else { table(shown) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.card, in: .rect(cornerRadius: Theme.cardRadius))
            .clipShape(.rect(cornerRadius: Theme.cardRadius))
            .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius).strokeBorder(Theme.line, lineWidth: 0.5))
            HStack {
                Text("Showing \(shown.count) of \(model.apps.count)").contentTransition(.numericText(value: Double(shown.count)))
                Text("· Sorted by \(sortDescription)")
                Spacer()
                Text("↑↓ move · ⏎ open posting · ⌘⏎ mark submitted").foregroundStyle(Theme.fg2)
            }
            .font(.system(size: 11.5)).foregroundStyle(Theme.fg2).padding(.horizontal, 6)
            .animation(Motion.a(.smooth), value: shown.count)
        }
        .padding(20)
        .navigationSubtitle(subtitle)
        // ⌘⏎ marks the selected to-do submitted (with Undo), as the footer promises.
        .background {
            Button("Mark submitted") { markSelectedSubmitted() }
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(!(model.app(model.selectedAppID)?.isTodo ?? false))
                .opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)
        }
        .inspector(isPresented: Binding(get: { model.selectedAppID != nil }, set: { if !$0 { model.selectedAppID = nil } })) {
            if let id = model.selectedAppID, let a = model.app(id) {
                ApplicationInspector(app: a).id(id).inspectorColumnWidth(min: 340, ideal: 400, max: 520)
            } else { Color.clear.inspectorColumnWidth(min: 340, ideal: 400, max: 520) }
        }
        .animation(Motion.spring, value: model.selectedAppID == nil)
    }

    private var subtitle: String {
        let interviews = model.apps.filter { $0.status == "interview" || $0.status == "assessment" }.count
        return "\(model.apps.count) applications · \(interviews) interviews or tests so far"
    }
    private var sortDescription: String {
        guard let s = sortOrder.first else { return "updated" }
        let key = "\(s.keyPath)"
        let name = key.contains("statusUpdatedAt") ? "updated" : key.contains("company") ? "company" : key.contains("role") ? "role" : key.contains("createdAt") ? "date added" : key.contains("status") ? "status" : "column"
        return "\(name), \(s.order == .reverse ? "newest first" : "oldest first")"
    }

    // MARK: Filter bar

    private func markSelectedSubmitted() {
        guard let id = model.selectedAppID, model.app(id)?.isTodo == true else { return }
        model.markSubmitted([id])
    }

    private var filterBar: some View {
        let apps = model.apps
        // Chips wrap onto a second line instead of sliding under the inspector.
        return VStack(alignment: .leading, spacing: 0) {
            FlowLayout(spacing: 8) {
                multi("Status", filters.statuses.count, StatusKind.allCases.map { ($0.rawValue, $0.label) }, $filters.statuses)
                multi("Type", filters.types.count, [("job", "Job"), ("internship", "Internship"), ("iefp_internship", "IEFP internship"), ("spontaneous", "Spontaneous")], $filters.types)
                multi("Source", filters.sources.count, Array(Set(apps.map(\.sourceLabel).filter { !$0.isEmpty })).sorted().map { ($0, $0) }, $filters.sources)
                multi("City", filters.cities.count, Array(Set(apps.compactMap(\.city))).sorted().map { ($0, $0) }, $filters.cities)
                multi("Work mode", filters.modes.count, [("onsite", "On-site"), ("hybrid", "Hybrid"), ("remote", "Remote")], $filters.modes)
                Menu {
                    Picker("Date added", selection: $filters.days) { Text("Any time").tag(0); Text("Last 7 days").tag(7); Text("Last 30 days").tag(30); Text("Last 90 days").tag(90) }.pickerStyle(.inline)
                } label: { chip("Date added", filters.days > 0 ? 1 : 0) }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                Menu {
                    Toggle("Has a reply", isOn: $filters.hasReply)
                    Toggle("Has an interview", isOn: $filters.hasInterview)
                    Toggle("Deadline within 7 days", isOn: $filters.deadlineSoon)
                } label: { chip("More filters", [filters.hasReply, filters.hasInterview, filters.deadlineSoon].filter { $0 }.count) }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                if !filters.isDefault {
                    Button("Clear") { animate { filters = AppFilters() } }.buttonStyle(.plain).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.acc)
                        .transition(.opacity.combined(with: .scale))
                }
            }
            .animation(Motion.a(.smooth), value: filters.isDefault)
            .padding(.vertical, 2)
        }
    }

    private func chip(_ title: String, _ count: Int) -> some View {
        HStack(spacing: 4) {
            Text(count > 0 ? "\(title) · \(count)" : title)
            Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold))
        }
        .font(.system(size: 12.5, weight: .semibold)).foregroundStyle(count > 0 ? Theme.acc : Theme.fg)
        .padding(.horizontal, 12).padding(.vertical, 6).background(count > 0 ? Theme.infoBg : Theme.fill, in: .capsule)
    }

    private func multi(_ title: String, _ count: Int, _ options: [(String, String)], _ binding: Binding<Set<String>>) -> some View {
        Menu {
            ForEach(options, id: \.0) { opt in
                Toggle(opt.1, isOn: Binding(get: { binding.wrappedValue.contains(opt.0) }, set: { on in if on { binding.wrappedValue.insert(opt.0) } else { binding.wrappedValue.remove(opt.0) } }))
            }
            if !binding.wrappedValue.isEmpty { Divider(); Button("Clear") { binding.wrappedValue = [] } }
        } label: { chip(title, count) }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
    }

    // MARK: Table

    private func table(_ shown: [Application]) -> some View {
        @Bindable var model = model
        return Table(shown, selection: $model.selectedAppID, sortOrder: $sortOrder, columnCustomization: $columns) {
            coreColumns
            moreColumns
            hiddenColumns
        }
        .contextMenu(forSelectionType: String.self) { ids in
            if let id = ids.first, let a = model.app(id) {
                Button("Open posting") { Opener.open(a.postingUrl) }.disabled(!model.online || a.postingUrl == nil)
                Button("Open application") { Opener.open(a.applyUrl) }.disabled(!model.online || a.applyUrl == nil)
                Button("Show folder") { if let p = model.paths.abs(a.folder) { Opener.reveal(p) } }.disabled(a.folder == nil)
                Divider()
                if a.isTodo { Button("Mark submitted") { model.markSubmitted([a.id]) }; Button("Mark skipped") { model.markSkipped([a.id]) } }
            }
        } primaryAction: { ids in if let id = ids.first, let a = model.app(id) { Opener.open(a.postingUrl) } }
        .scrollContentBackground(.hidden)
        .transition(.opacity)
    }


    @TableColumnBuilder<Application, KeyPathComparator<Application>>
    private var coreColumns: some TableColumnContent<Application, KeyPathComparator<Application>> {
            TableColumn("Company", value: \.company) { a in
                HStack(spacing: 8) { Avatar(name: a.company, size: 22); Text(a.company).fontWeight(.semibold).lineLimit(1) }
            }.width(min: 130, ideal: 180).customizationID("company")
            TableColumn("Role", value: \.role) { a in Text(a.role).lineLimit(1) }.width(min: 150, ideal: 230).customizationID("role")
            TableColumn("Status", value: \.status) { a in
                Menu {
                    ForEach(StatusKind.allCases, id: \.self) { k in Button(k.label) { model.setStatus(a.id, to: k.rawValue) } }
                } label: { StatusPill(kind: a.statusKind) }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            }.width(min: 100, ideal: 120).customizationID("status")
            TableColumn("Updated", value: \.statusUpdatedAt) { a in Text(a.updatedText).foregroundStyle(Theme.fg2) }.width(70).customizationID("updated")
            TableColumn("Next step", value: \.nextStepSort) { a in Text(a.nextStep ?? "—").lineLimit(1).foregroundStyle(Theme.fg2) }.width(min: 120, ideal: 180).customizationID("next")
    }

    @TableColumnBuilder<Application, KeyPathComparator<Application>>
    private var moreColumns: some TableColumnContent<Application, KeyPathComparator<Application>> {
        TableColumn("Source", value: \.sourceLabel) { a in Text(a.sourceLabel).foregroundStyle(Theme.fg2) }.width(min: 80, ideal: 110).customizationID("source")
        TableColumn("Type", value: \.type) { a in Text(a.typeLabel).foregroundStyle(Theme.fg2) }.width(min: 70, ideal: 100).customizationID("type").defaultVisibility(.hidden)
        TableColumn("Location", value: \.citySort) { a in Text(a.city ?? "").foregroundStyle(Theme.fg2) }.width(min: 70, ideal: 90).customizationID("location").defaultVisibility(.hidden)
        TableColumn("Mode", value: \.modeSort) { a in Text(a.modeLabel).foregroundStyle(Theme.fg2) }.width(70).customizationID("mode").defaultVisibility(.hidden)
    }

    @TableColumnBuilder<Application, KeyPathComparator<Application>>
    private var hiddenColumns: some TableColumnContent<Application, KeyPathComparator<Application>> {
        TableColumn("Interview", value: \.interviewSort) { a in Text(a.interviewText).foregroundStyle(Theme.fg2) }.width(min: 90, ideal: 120).customizationID("interview").defaultVisibility(.hidden)
        TableColumn("Deadline", value: \.deadlineSort) { a in Text(a.deadlineText).foregroundStyle(Theme.fg2) }.width(70).customizationID("deadline").defaultVisibility(.hidden)
        TableColumn("Added", value: \.createdAt) { a in Text(a.addedText).foregroundStyle(Theme.fg2) }.width(70).customizationID("added").defaultVisibility(.hidden)
        TableColumn("ID", value: \.id) { a in Text(a.id).font(.system(size: 12, design: .monospaced)).foregroundStyle(Theme.fg2) }.width(60).customizationID("id").defaultVisibility(.hidden)
    }

    private var skeletonRows: some View {
        VStack(spacing: 0) {
            ForEach(0..<9, id: \.self) { i in
                HStack(spacing: 14) {
                    Avatar(name: "Company", size: 22)
                    Text("Company name").frame(width: 150, alignment: .leading)
                    Text("Software Engineer role").frame(width: 220, alignment: .leading)
                    StatusPill(kind: .submitted)
                    Spacer()
                }
                .padding(.horizontal, 16).padding(.vertical, 11)
                if i < 8 { HRule() }
            }
            Spacer()
        }
        .skeleton(true)
    }
}

extension Application {
    var nextStepSort: String { nextStep ?? "" }
    var citySort: String { city ?? "" }
    var modeSort: String { workMode ?? "" }
    var interviewSort: String { interviewAt ?? "" }
    var deadlineSort: String { deadline ?? "" }
    var updatedText: String { statusDate.map { Fmt.dayMonth($0) } ?? "" }
    var addedText: String { createdDate.map { Fmt.dayMonth($0) } ?? "" }
    var interviewText: String { interviewDate.map { Fmt.interview($0) } ?? "—" }
    var deadlineText: String { deadlineDate.map { Fmt.dayMonth($0) } ?? "—" }
}
