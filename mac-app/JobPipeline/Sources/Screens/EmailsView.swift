import SwiftUI
import GRDB

struct EmailsView: View {
    @Environment(AppModel.self) private var model
    @State private var live = LiveList<EmailRecord>()
    @State private var filter = "all"
    @State private var expanded: Int64?

    private var shown: [EmailRecord] {
        let q = model.search.lowercased()
        return (live.items ?? []).filter { e in
            (filter == "all" || e.status == filter) && (q.isEmpty || ((e.company ?? "") + e.toAddr + e.subject).lowercased().contains(q))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            LensPicker(items: [("all", "All"), ("sent", "Sent"), ("draft", "Drafts"), ("failed", "Failed")], selection: $filter, compact: true)
            VStack(spacing: 0) {
                if live.items == nil {
                    ForEach(0..<5, id: \.self) { i in row(.placeholder(i)).skeleton(true); if i < 4 { HRule() } }
                    Spacer()
                } else if live.items!.isEmpty {
                    EmptyState(symbol: "paperplane", title: "No emails sent yet", message: "Spontaneous applications you approve and the pipeline sends are listed here.")
                } else if shown.isEmpty {
                    EmptyState(symbol: "line.3.horizontal.decrease.circle", title: "No matches", message: "No emails match these filters.", actionTitle: "Clear filters") { filter = "all"; model.search = "" }
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(shown.enumerated()), id: \.element.id) { i, e in
                                if i > 0 { HRule() }
                                VStack(alignment: .leading, spacing: 8) {
                                    row(e).contentShape(.rect).onTapGesture { animate(.smooth) { expanded = expanded == e.id ? nil : e.id } }
                                    if expanded == e.id {
                                        Text(e.body).font(.system(size: 12.5)).textSelection(.enabled).padding(12).frame(maxWidth: .infinity, alignment: .leading).background(Theme.inset, in: .rect(cornerRadius: 10))
                                            .transition(.opacity.combined(with: .move(edge: .top)))
                                    }
                                }
                                .padding(.vertical, 6)
                            }
                        }
                        .padding(.horizontal, 20).animation(Motion.a(.smooth), value: shown.map(\.id))
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity).card()
        }
        .padding(20)
        .navigationSubtitle("\(live.items?.filter { $0.status == "sent" }.count ?? 0) sent · drafts wait in To-do")
        .task { await live.observe(model, ValueObservation.tracking { db in try EmailRecord.order(Column("sent_at").desc, Column("id").desc).fetchAll(db) }) }
    }

    private func row(_ e: EmailRecord) -> some View {
        let reply = model.recentReplies.first { $0.applicationId == e.applicationId && e.applicationId != nil && $0.category != "received" }
        return HStack(spacing: 12) {
            Avatar(name: e.company ?? "?", size: 34)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(e.company ?? "Unknown").font(.system(size: 13.5, weight: .semibold)).lineLimit(1).layoutPriority(1)
                    Text(e.toAddr).font(.system(size: 12.5)).foregroundStyle(Theme.fg2).lineLimit(1).truncationMode(.middle)
                }
                Text(e.subject).font(.system(size: 12.5)).foregroundStyle(Theme.fg2).lineLimit(1)
                if let a = e.attachment { Label((a as NSString).lastPathComponent, systemImage: "paperclip").font(.system(size: 11.5)).foregroundStyle(Theme.fg2).lineLimit(1) }
            }
            Spacer(minLength: 8)
            // Fixed columns so language, status, reply and date line up from row to row.
            Pill(text: (e.language ?? "EN").uppercased(), size: 10.5).opacity(e.language == nil ? 0 : 1).accessibilityHidden(e.language == nil)
                .frame(width: 34, alignment: .leading)
            statusPill(e).frame(width: 136, alignment: .leading)  // fits "Waiting for approval"
            Group {
                if let r = reply { Pill(text: "Reply · \(r.categoryLabel)", fg: ReplyStyle.colors(r.category).0, bg: ReplyStyle.colors(r.category).1) }
                else { Text("No reply").font(.system(size: 12)).foregroundStyle(Theme.fg2).opacity(e.status == "sent" ? 1 : 0).accessibilityHidden(e.status != "sent") }
            }
            .frame(width: 150, alignment: .leading)
            Text(e.sentAt.flatMap(Fmt.date).map(Fmt.dayMonth) ?? "").font(.system(size: 12.5)).monospacedDigit().foregroundStyle(Theme.fg2).frame(width: 52, alignment: .trailing)
        }
    }

    @ViewBuilder private func statusPill(_ e: EmailRecord) -> some View {
        switch e.status {
        case "sent": Pill(text: "Sent", fg: Theme.ok, bg: Theme.okBg)
        case "failed": Pill(text: "Failed", fg: Theme.err, bg: Theme.errBg).help(e.error ?? "")
        default: Button { model.go(.todo) } label: { Pill(text: "Waiting for approval", fg: Theme.warn, bg: Theme.warnBg) }.buttonStyle(.plain)
        }
    }
}
