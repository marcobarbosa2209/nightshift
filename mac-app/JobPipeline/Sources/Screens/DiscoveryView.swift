import SwiftUI
import GRDB

struct DiscoveryView: View {
    @Environment(AppModel.self) private var model
    @State private var live = LiveList<DiscoveryItem>()
    @State private var iefpFirst = true
    @State private var needEmail = false
    @State private var needForm = false
    @State private var city = ""
    @State private var local: [DiscoveryItem]?

    private var items: [DiscoveryItem]? { local ?? live.items }
    private var queued: Set<String> { Set((model.kvValue("app.spontaneous_queue", as: [String].self)) ?? []) }

    private var shown: [DiscoveryItem] {
        let q = model.search.lowercased()
        var r = (items ?? []).filter { d in
            (!needEmail || d.routeType == "email") && (!needForm || d.routeType == "form") && (city.isEmpty || d.city == city) &&
            (q.isEmpty || (d.company + (d.summary ?? "") + (d.city ?? "")).lowercased().contains(q))
        }
        if iefpFirst { r.sort { ($0.iefp ? 0 : 1) < ($1.iefp ? 0 : 1) } }
        return r
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                toggleChip("IEFP first", $iefpFirst); toggleChip("Has email", $needEmail); toggleChip("Has form", $needForm)
                Menu { Picker("City", selection: $city) { Text("All cities").tag(""); ForEach(Array(Set((items ?? []).compactMap(\.city))).sorted(), id: \.self) { Text($0).tag($0) } }.pickerStyle(.inline) } label: {
                    HStack(spacing: 4) { Text(city.isEmpty ? "City" : city); Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)) }
                        .font(.system(size: 12.5, weight: .semibold)).padding(.horizontal, 12).padding(.vertical, 6).background(city.isEmpty ? Theme.fill : Theme.infoBg, in: .capsule)
                }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                Spacer()
            }
            VStack(spacing: 0) {
                if items == nil {
                    ForEach(0..<6, id: \.self) { i in row(.placeholder(i)).skeleton(true); if i < 5 { HRule() } }
                    Spacer()
                } else if items!.isEmpty {
                    EmptyState(symbol: "safari", title: "Nothing discovered yet", message: "Turn on Discovery in a run and browser agents will look at Porto and Braga company sites.", actionTitle: "Run now…") { model.showRunSheet = true }
                } else if shown.isEmpty {
                    EmptyState(symbol: "line.3.horizontal.decrease.circle", title: "No matches", message: "No companies match these filters.", actionTitle: "Clear filters") { animate { needEmail = false; needForm = false; city = ""; model.search = "" } }
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(shown.enumerated()), id: \.element.id) { i, d in
                                if i > 0 { HRule() }
                                row(d).transition(.asymmetric(insertion: .opacity.combined(with: .move(edge: .top)), removal: .opacity.combined(with: .scale(scale: 0.96))))
                            }
                        }
                        .padding(.horizontal, 20).animation(Motion.a(.smooth), value: shown.map(\.id))
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity).card()
        }
        .padding(20)
        .navigationSubtitle("\(items?.count ?? 0) companies found in Porto and Braga")
        .task { await live.observe(model, ValueObservation.tracking { db in try DiscoveryItem.order(Column("found_at").desc, Column("id")).fetchAll(db) }) }
        .onChange(of: live.items?.map(\.status)) { _, _ in local = nil }
    }

    private func toggleChip(_ t: String, _ b: Binding<Bool>) -> some View {
        Button { animate(.snappy) { b.wrappedValue.toggle() } } label: {
            Text(t).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(b.wrappedValue ? Theme.acc : Theme.fg)
                .padding(.horizontal, 12).padding(.vertical, 6).background(b.wrappedValue ? Theme.infoBg : Theme.fill, in: .capsule)
        }.buttonStyle(.plain)
    }

    private func row(_ d: DiscoveryItem) -> some View {
        let isQueued = queued.contains(d.company)
        // Wide window: one line with fixed status and action columns. Narrow window: status and actions move
        // under the company instead of squeezing its name into a one-letter column.
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 12) {
                Avatar(name: d.company, size: 38)
                info(d).frame(minWidth: 220, idealWidth: 280, maxWidth: .infinity, alignment: .leading)
                // "Open site" is always the right-most button, so it lines up from row to row.
                statusPill(d, queued: isQueued).frame(width: 128, alignment: .leading)
                actions(d, isQueued).frame(minWidth: 364, alignment: .trailing)  // widest case: Queue + Don't contact + Open site
            }
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 12) {
                    Avatar(name: d.company, size: 38)
                    info(d).frame(maxWidth: .infinity, alignment: .leading)
                }
                HStack(spacing: 8) {
                    statusPill(d, queued: isQueued)
                    Spacer(minLength: 8)
                    actions(d, isQueued)
                }
                .padding(.leading, 50)
            }
        }
        .padding(.vertical, 12)
    }

    private func info(_ d: DiscoveryItem) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(d.company).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                if d.iefp { Pill(text: "IEFP", fg: Theme.intv, bg: Theme.intvBg, size: 10.5) }
                Text(d.city ?? "").font(.system(size: 12.5)).foregroundStyle(Theme.fg2).lineLimit(1)
            }
            Text(d.summary ?? "").font(.system(size: 12.5)).foregroundStyle(Theme.fg2).lineLimit(1)
            HStack(spacing: 8) {
                Label(routeText(d), systemImage: routeIcon(d)).font(.system(size: 12)).foregroundStyle(Theme.fg2).lineLimit(1)
                if !d.postingList.isEmpty { Text("· \(d.postingList.count) \(d.postingList.count == 1 ? "posting" : "postings")").font(.system(size: 12)).foregroundStyle(Theme.fg2).lineLimit(1) }
            }
        }
    }

    private func actions(_ d: DiscoveryItem, _ isQueued: Bool) -> some View {
        HStack(spacing: 6) {
            if d.status == "new" && d.routeType != "none" && d.routeType != nil && !isQueued {
                Button("Queue application") { queue(d) }.buttonStyle(.soft).controlSize(.small)
            }
            if d.status == "dont_contact" { Button("Undo") { set(d, "new") }.buttonStyle(.soft).controlSize(.small) }
            else if d.status == "new" || d.status == "no_route" { Button("Don't contact") { set(d, "dont_contact") }.buttonStyle(.soft).controlSize(.small).foregroundStyle(Theme.err) }
            Button("Open site") { Opener.open(d.website) }.buttonStyle(.soft).controlSize(.small).offlineDisabled(model.online).disabled(d.website == nil)
        }
        .fixedSize()
    }

    @ViewBuilder private func statusPill(_ d: DiscoveryItem, queued: Bool) -> some View {
        if queued && d.status == "new" { Pill(text: "Queued", fg: Theme.info, bg: Theme.infoBg) }
        else {
            switch d.status {
            case "emailed": Pill(text: "Emailed", fg: Theme.ok, bg: Theme.okBg)
            case "applied": Pill(text: "Applied", fg: Theme.ok, bg: Theme.okBg)
            case "no_route": Pill(text: "No route")
            case "dont_contact": Pill(text: "Don't contact", fg: Theme.err, bg: Theme.errBg)
            default: Pill(text: "Not yet contacted", fg: Theme.warn, bg: Theme.warnBg)
            }
        }
    }
    private func routeText(_ d: DiscoveryItem) -> String {
        switch d.routeType { case "email": d.routeTarget ?? "CV email"; case "form": "Application form"; case "posting": "Open posting"; default: "No route found" }
    }
    private func routeIcon(_ d: DiscoveryItem) -> String {
        switch d.routeType { case "email": "envelope"; case "form": "doc.text"; case "posting": "briefcase"; default: "nosign" }
    }

    private func set(_ d: DiscoveryItem, _ status: String) {
        guard let id = d.id else { return }
        let old = local ?? live.items
        model.commit("update the company", apply: { local = (local ?? live.items)?.map { var x = $0; if x.id == id { x.status = status }; return x } },
                     rollback: { local = old }, affectsExport: false) { db in
            try db.execute(sql: "UPDATE discovery SET status = ? WHERE id = ?", arguments: [status, id])
        }
    }

    private func queue(_ d: DiscoveryItem) {
        var list = (model.kvValue("app.spontaneous_queue", as: [String].self)) ?? []
        guard !list.contains(d.company) else { return }
        list.append(d.company)
        if let data = try? JSONEncoder().encode(list), let s = String(data: data, encoding: .utf8) {
            model.writeKV("app.spontaneous_queue", json: s)
            model.toast("\(d.company) queued for a spontaneous application on the next run")
        }
    }
}
