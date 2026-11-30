import SwiftUI
import GRDB

struct CompaniesView: View {
    @Environment(AppModel.self) private var model
    @State private var live = LiveList<CompanyRow>()
    @State private var local: [CompanyRow]?
    @State private var onlyLimited = false

    private var rows: [CompanyRow]? { local ?? live.items }
    private var shown: [CompanyRow] {
        let q = model.search.lowercased()
        return (rows ?? []).filter { (q.isEmpty || $0.company.name.lowercased().contains(q)) && (!onlyLimited || $0.slotsLeft == 0 || $0.company.skip) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Button { animate(.snappy) { onlyLimited.toggle() } } label: {
                    Text("Limit reached or skipped").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(onlyLimited ? Theme.acc : Theme.fg)
                        .padding(.horizontal, 12).padding(.vertical, 6).background(onlyLimited ? Theme.infoBg : Theme.fill, in: .capsule)
                }.buttonStyle(.plain)
                Spacer()
            }
            VStack(spacing: 0) {
                if rows == nil {
                    ForEach(0..<6, id: \.self) { i in row(.placeholder(i)).skeleton(true); if i < 5 { HRule() } }
                    Spacer()
                } else if rows!.isEmpty {
                    EmptyState(symbol: "building.2", title: "No companies yet", message: "Companies appear as the pipeline finds postings.")
                } else if shown.isEmpty {
                    EmptyState(symbol: "magnifyingglass", title: "No matches", message: "No companies match these filters.", actionTitle: "Clear filters") { onlyLimited = false; model.search = "" }
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(shown.enumerated()), id: \.element.id) { i, r in
                                if i > 0 { HRule() }
                                row(r).transition(.opacity)
                            }
                        }
                        .padding(.horizontal, 20).animation(Motion.a(.smooth), value: shown.map(\.id))
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity).card()
        }
        .padding(20)
        .navigationSubtitle("\(rows?.count ?? 0) companies")
        .task { await live.observe(model, ValueObservation.tracking(Self.fetch)) }
        .onChange(of: live.items?.map { "\($0.id)\($0.company.skip)" }) { _, _ in local = nil }
    }

    private func row(_ r: CompanyRow) -> some View {
        HStack(spacing: 12) {
            Avatar(name: r.company.name, size: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text(r.company.name).font(.system(size: 13.5, weight: .semibold)).lineLimit(1)
                HStack(spacing: 6) {
                    Text("\(r.total) \(r.total == 1 ? "application" : "applications")").font(.system(size: 12)).foregroundStyle(Theme.fg2)
                    if let l = r.lastApplied.flatMap(Fmt.date) { Text("· last \(Fmt.dayMonth(l))").font(.system(size: 12)).foregroundStyle(Theme.fg2) }
                }
            }
            .frame(minWidth: 140, idealWidth: 200, maxWidth: 200, alignment: .leading)
            // Up to three status pills when there's room, only the main one in a narrow window.
            ViewThatFits(in: .horizontal) {
                statusPills(r, 3)
                statusPills(r, 1)
            }
            .frame(minWidth: 120, alignment: .leading)
            Spacer(minLength: 8)
            if let t = r.limitText {
                VStack(alignment: .trailing, spacing: 3) {
                    Text(t).font(.system(size: 12.5, weight: .medium)).foregroundStyle(r.slotsLeft == 0 ? Theme.warn : Theme.fg).lineLimit(1).fixedSize()
                    HStack(spacing: 3) { ForEach(0..<(r.company.limitCount ?? 0), id: \.self) { i in Capsule().fill(i < r.submittedInWindow ? Theme.sel : Theme.track).frame(width: 14, height: 5) } }
                    if r.company.limitSource == "stated on posting" { Text("stated by the company").font(.system(size: 11)).foregroundStyle(Theme.fg2) }
                }
                .frame(width: 160, alignment: .trailing)  // fixed column, so the notes and Skip controls line up
            } else { Color.clear.frame(width: 160, height: 1) }
            NotesField(name: r.company.name, value: r.company.notes ?? "") { setNotes(r, $0) }
            Toggle("Skip", isOn: Binding(get: { r.company.skip }, set: { setSkip(r, $0) })).toggleStyle(.switch).tint(.red).labelsHidden().help("Never apply to this company")
            Text("Skip").font(.system(size: 12)).foregroundStyle(Theme.fg2).fixedSize()
        }
        .padding(.vertical, 10)
    }

    private func statusPills(_ r: CompanyRow, _ n: Int) -> some View {
        HStack(spacing: 4) {
            ForEach(r.statuses.sorted { $0.value > $1.value }.prefix(n), id: \.key) { k, v in
                let kind = StatusKind(rawValue: k) ?? .skipped
                Pill(text: "\(v) \(kind.label.lowercased())", fg: kind.fg, bg: kind.bg, size: 10.5)
            }
        }
    }

    private func setSkip(_ r: CompanyRow, _ on: Bool) {
        let old = local ?? live.items
        let name = r.company.name
        model.commit("update the company", apply: { local = (local ?? live.items)?.map { var x = $0; if x.company.name == name { x.company.skip = on }; return x } },
                     rollback: { local = old }) { db in try db.execute(sql: "UPDATE companies SET skip = ? WHERE name = ?", arguments: [on, name]) }
    }
    private func setNotes(_ r: CompanyRow, _ text: String) {
        let old = local ?? live.items
        let name = r.company.name
        let v = text.nilIfEmpty
        model.commit("save the note", apply: { local = (local ?? live.items)?.map { var x = $0; if x.company.name == name { x.company.notes = v }; return x } },
                     rollback: { local = old }) { db in try db.execute(sql: "UPDATE companies SET notes = ? WHERE name = ?", arguments: [v, name]) }
    }

    nonisolated static func fetch(_ db: Database) throws -> [CompanyRow] {
        let companies = try Company.order(Column("name")).fetchAll(db)
        var stats: [String: (total: Int, last: String?, statuses: [String: Int])] = [:]
        for r in try Row.fetchAll(db, sql: "SELECT company, status, COUNT(*) n, MAX(status_updated_at) last FROM applications GROUP BY company, status") {
            let c: String = r["company"]; var e = stats[c] ?? (0, nil, [:])
            e.total += r["n"] as Int; e.statuses[r["status"]] = r["n"]
            if let l: String = r["last"], (e.last ?? "") < l { e.last = l }
            stats[c] = e
        }
        var rows: [CompanyRow] = []
        for c in companies {
            let days = c.limitDays ?? 30
            let n = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM applications WHERE company = ? AND status IN ('submitted','interview','assessment','rejected','offer') AND status_updated_at >= strftime('%Y-%m-%dT%H:%M:%SZ','now', ?)", arguments: [c.name, "-\(days) days"]) ?? 0
            let s = stats[c.name]
            rows.append(CompanyRow(company: c, total: s?.total ?? 0, submittedInWindow: n, lastApplied: s?.last, statuses: s?.statuses ?? [:]))
        }
        return rows.sorted { ($0.lastApplied ?? "") > ($1.lastApplied ?? "") }
    }
}

struct NotesField: View {
    let name: String
    let value: String
    let onCommit: (String) -> Void
    @State private var open = false
    @State private var text = ""
    var body: some View {
        Button { text = value; open = true } label: {
            Image(systemName: value.isEmpty ? "note.text.badge.plus" : "note.text").foregroundStyle(value.isEmpty ? Theme.fg2 : Theme.acc)
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(.plain).help(value.isEmpty ? "Add a note" : value).accessibilityLabel("Notes for \(name)")
        .popover(isPresented: $open) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Notes · \(name)").font(.system(size: 13, weight: .semibold))
                TextEditor(text: $text).frame(width: 260, height: 100).font(.system(size: 13))
                HStack { Spacer(); Button("Save") { onCommit(text); open = false }.buttonStyle(.primary).controlSize(.small) }
            }.padding(14)
        }
    }
}
