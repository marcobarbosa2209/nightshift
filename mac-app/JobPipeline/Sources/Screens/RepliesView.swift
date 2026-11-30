import SwiftUI
import GRDB

struct ReplyRow: View {
    @Environment(AppModel.self) private var model
    let reply: Reply
    var compact = false
    @State private var showDate = false
    @State private var pickedDate = Calendar.current.date(byAdding: .day, value: 3, to: .now) ?? .now

    var body: some View {
        let colors = ReplyStyle.colors(reply.category)
        let app = model.app(reply.applicationId)
        HStack(alignment: .center, spacing: 12) {
            Pill(text: reply.categoryLabel, fg: colors.0, bg: colors.1).frame(width: 96, alignment: .leading)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    // The unread dot keeps its slot when read, so company names stay in one column.
                    if !compact {
                        Circle().fill(Theme.sel).frame(width: 7, height: 7)
                            .scaleEffect(reply.seen ? 0.2 : 1).opacity(reply.seen ? 0 : 1)
                            .animation(Motion.a(.smooth), value: reply.seen)
                            .accessibilityHidden(true)
                    }
                    Text(reply.company ?? "Unknown").font(.system(size: 13, weight: .semibold)).lineLimit(1).layoutPriority(1)
                    if let app { Text("· \(app.role)").font(.system(size: 13)).foregroundStyle(Theme.fg2).lineLimit(1) }
                }
                Text((reply.snippet ?? reply.subject ?? "").cleanedSnippet).font(.system(size: 12.5)).foregroundStyle(Theme.fg2).lineLimit(1)
            }
            Spacer(minLength: 8)
            actions(app)
            // Fixed-width, right-aligned date as the last column, so dates line up whatever buttons a row has.
            Text(reply.received.map { Fmt.dayMonth($0) } ?? "").font(.system(size: 12.5)).monospacedDigit().foregroundStyle(Theme.fg2)
                .frame(width: 56, alignment: .trailing)
        }
        .contentShape(.rect)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private func actions(_ app: Application?) -> some View {
        HStack(spacing: 6) {
            if reply.category == "interview" {
                Button("Add to Calendar") { addToCalendar(app) }.buttonStyle(.soft).controlSize(.small)
                    .popover(isPresented: $showDate) {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("When is the interview?").font(.system(size: 13, weight: .semibold))
                            DatePicker("", selection: $pickedDate).labelsHidden().datePickerStyle(.graphical)
                            HStack { Spacer(); Button("Add") { showDate = false; confirmDate(app) }.buttonStyle(.primary).controlSize(.small) }
                        }.padding(14).frame(width: 260)
                    }
            }
            if reply.gmailUrl != nil && (reply.category == "assessment" || reply.category == "interview" || !compact) {
                Button("Open in Gmail") { openGmail() }.buttonStyle(.soft).controlSize(.small).offlineDisabled(model.online)
            }
        }
        .fixedSize()  // buttons keep one-line labels; the text column truncates instead
    }

    private func openGmail() {
        model.markReplySeen(reply.gmailId)
        Opener.open(reply.gmailUrl)
    }

    private func addToCalendar(_ app: Application?) {
        if let d = app?.interviewDate { add(d, app) } else { showDate = true }
    }
    private func confirmDate(_ app: Application?) {
        if let id = reply.applicationId { model.setInterview(id, pickedDate) }
        add(pickedDate, app)
    }
    private func add(_ date: Date, _ app: Application?) {
        let title = "Interview · \(reply.company ?? app?.company ?? "")"
        let notes = [app?.role, reply.subject, reply.gmailUrl].compactMap { $0 }.joined(separator: "\n")
        Task {
            do {
                try await CalendarService.add(title: title, start: date, notes: notes, url: reply.gmailUrl.flatMap(URL.init))
                model.toast("Added to Calendar: \(Fmt.interview(date))")
                model.markReplySeen(reply.gmailId)
            } catch { model.toast(error.localizedDescription, kind: .error) }
        }
    }
}

extension String {
    /// Gmail snippets arrive HTML-escaped (`We&#39;ve`) and padded with zero-width characters; show plain text.
    var cleanedSnippet: String {
        var s = self.replacing(/&#(\d+);/) { m -> String in
            guard let n = UInt32(String(m.output.1)), let u = Unicode.Scalar(n) else { return " " }
            return String(Character(u))
        }
        for (k, v) in [("&quot;", "\""), ("&apos;", "'"), ("&lt;", "<"), ("&gt;", ">"), ("&nbsp;", " "), ("&amp;", "&")] {
            s = s.replacingOccurrences(of: k, with: v)
        }
        s.unicodeScalars.removeAll(where: { [0x200B, 0x200C, 0x200D, 0x2060, 0xFEFF, 0x034F, 0x00AD].contains($0.value) })
        return s.replacing(/\s+/, with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: Screen

@MainActor @Observable
final class RepliesModel {
    var items: [Reply]?
}

struct RepliesView: View {
    @Environment(AppModel.self) private var model
    @State private var category: String? = nil
    @State private var items: [Reply]?

    private var filtered: [Reply] {
        let q = model.search.lowercased()
        return (items ?? []).filter { r in
            (category == nil || r.category == category) &&
            (q.isEmpty || ((r.company ?? "") + (r.subject ?? "") + (r.snippet ?? "")).lowercased().contains(q))
        }
    }

    var body: some View {
        let all = items ?? []
        VStack(spacing: 16) {
            HStack(spacing: 12) {
                stat("Replies", "\(all.count)")
                stat("Interviews", "\(all.filter { $0.category == "interview" }.count)", tint: Theme.intv)
                stat("Coding tests", "\(all.filter { $0.category == "assessment" }.count)", tint: Theme.intv)
                stat("Rejections", "\(all.filter { $0.category == "rejection" }.count)", tint: Theme.mute)
                stat("Response rate", rate(all))
            }
            .skeleton(items == nil)
            LensPicker(items: [(String?.none, "All"), ("interview", "Interviews"), ("assessment", "Coding tests"), ("rejection", "Rejections"), ("received", "Received"), ("other", "Other")], selection: $category, compact: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            VStack(spacing: 0) {
                if items == nil {
                    ForEach(0..<5, id: \.self) { i in ReplyRow(reply: .placeholder(i)).padding(.vertical, 12).skeleton(true); if i < 4 { HRule() } }
                } else if all.isEmpty {
                    EmptyState(symbol: "envelope.open", title: "No replies yet", message: "Companies' answers appear here after the Gmail pass at the end of each run.")
                } else if filtered.isEmpty {
                    EmptyState(symbol: "line.3.horizontal.decrease.circle", title: "No matches", message: "No replies match these filters.", actionTitle: "Clear filters") { category = nil; model.search = "" }
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(filtered.enumerated()), id: \.element.id) { i, r in
                                if i > 0 { HRule() }
                                ReplyRow(reply: r).padding(.vertical, 12)
                                    .transition(.asymmetric(insertion: .opacity.combined(with: .move(edge: .top)), removal: .opacity))
                            }
                        }
                        .padding(.horizontal, 20).animation(Motion.a(.smooth), value: filtered.map(\.id))
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity).card()
        }
        .padding(20)
        .navigationSubtitle("\(model.badges.repliesNew) new")
        .task { await observe() }
    }

    private func stat(_ t: String, _ v: String, tint: Color = Theme.fg) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(v).font(.system(size: 24, weight: .bold, design: .rounded)).foregroundStyle(tint).contentTransition(.numericText())
            Text(t).font(.system(size: 12.5)).foregroundStyle(Theme.fg2)
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading).card(radius: 16)
    }

    private func rate(_ all: [Reply]) -> String {
        let submitted = model.apps.filter { ["submitted", "interview", "assessment", "rejected", "offer"].contains($0.status) }.count
        guard submitted > 0 else { return "–" }
        let responded = Set(all.filter { $0.category != "received" }.compactMap(\.applicationId)).count
        return "\(Int((Double(responded) / Double(submitted) * 100).rounded()))%"
    }

    private func observe() async {
        guard let pool = model.pool else { return }
        let obs = ValueObservation.tracking { db in try Reply.order(Column("received_at").desc).fetchAll(db) }
        do {
            for try await v in obs.values(in: pool) {
                if model.pendingWrites > 0 { continue }
                animate { items = v }
            }
        } catch { model.toast("Couldn't load replies. \(error.localizedDescription)", kind: .error) }
    }
}
