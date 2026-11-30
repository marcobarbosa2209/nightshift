import SwiftUI
import GRDB

struct AppDetailData: Sendable {
    var description: String?
    var events: [AppEvent] = []
    var emails: [EmailRecord] = []
    var replies: [Reply] = []
    var plan: PrefillPlan?
    var questions: [Question] = []
}

enum FileText {
    static func read(_ path: String?) async -> String? {
        guard let path else { return nil }
        return await Task.detached { try? String(contentsOfFile: path, encoding: .utf8) }.value
    }
    static func image(_ path: String) async -> NSImage? {
        await Task.detached { NSImage(contentsOfFile: path) }.value
    }
}

enum InspectorTab: String, CaseIterable, Identifiable {
    case posting = "Posting", resume = "Resume", letter = "Letter", form = "Form", shots = "Shots", timeline = "Timeline", emails = "Emails", notes = "Notes"
    var id: String { rawValue }
}

struct ApplicationInspector: View {
    @Environment(AppModel.self) private var model
    let app: Application
    @State private var tab: InspectorTab = .timeline
    @State private var detail: AppDetailData?
    @Namespace private var ns
    @State private var showInterview = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                header
                infoCard
                tabs
                Group {
                    switch tab {
                    case .posting: PostingTab(app: app, detail: detail)
                    case .resume: ResumeTab(app: app)
                    case .letter: LetterTab(app: app)
                    case .form: FormTab(app: app, detail: detail)
                    case .shots: ShotsTab(app: app)
                    case .timeline: TimelineTab(detail: detail)
                    case .emails: EmailsTab(app: app, detail: detail)
                    case .notes: NotesTab(app: app)
                    }
                }
                .id(tab)
                .transition(.opacity.combined(with: .offset(y: 6)))
            }
            .padding(16)
        }
        .background(Theme.card)
        .foregroundStyle(Theme.fg)   // the inspector column doesn't follow the window's dark appearance for .primary
        .task(id: app.id) { await observe() }
        .animation(Motion.a(.smooth(duration: 0.25)), value: tab)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                Avatar(name: app.company, size: 42)
                VStack(alignment: .leading, spacing: 3) {
                    Text(app.role).font(.system(size: 17, weight: .bold)).fixedSize(horizontal: false, vertical: true)
                    Text("\(app.company) · \(app.placeLine)").font(.system(size: 12.5)).foregroundStyle(Theme.fg2)
                    Menu {
                        ForEach(StatusKind.allCases, id: \.self) { k in Button(k.label) { model.setStatus(app.id, to: k.rawValue) } }
                    } label: { StatusPill(kind: app.statusKind) }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                }
                Spacer(minLength: 0)
                Button { model.selectedAppID = nil } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.fg2.opacity(0.6)) }.buttonStyle(.plain).accessibilityLabel("Close inspector")
            }
            HStack(spacing: 8) {
                linkButton("Posting ↗", url: app.postingUrl)
                linkButton("Application ↗", url: app.applyUrl)
                Button("Show folder") { if let p = model.paths.abs(app.folder) { Opener.reveal(p) } }.buttonStyle(.soft).controlSize(.small).disabled(app.folder == nil)
            }
        }
    }

    private func linkButton(_ t: String, url: String?) -> some View {
        Button(t) { Opener.open(url) }.buttonStyle(.soft).controlSize(.small).disabled(url == nil || !model.online).help(model.online ? "" : "You're offline")
    }

    private var infoCard: some View {
        VStack(spacing: 0) {
            infoRow("Next step") { EditableText(value: app.nextStep ?? "", placeholder: "Add a next step") { model.setNextStep(app.id, $0) } }
            HRule()
            infoRow("Interview") {
                Button { showInterview = true } label: { Text(app.interviewDate.map(Fmt.interview) ?? "Set a date…").foregroundStyle(app.interviewAt == nil ? Theme.acc : Theme.fg) }.buttonStyle(.plain)
                    .popover(isPresented: $showInterview) { InterviewPicker(app: app) }
            }
            if let reason = app.screenReason {
                HRule()
                infoRow("Screening") { Text("\(app.screenDecision == "skip" ? "Skipped" : "Accepted") · \(reason)") }
            }
            if let g = app.gaps, !g.isEmpty { HRule(); infoRow("Gaps noted") { Text(g) } }
            if let run = model.runs.first(where: { $0.id == app.runId }) {
                HRule()
                infoRow("Processed by") {
                    Button("\(run.started.map { "\(Fmt.dayMonth($0)), \(Fmt.time($0))" } ?? "") · \(run.isLive ? "live run" : "dry run")") { model.selectedRunID = run.id; model.go(.runs) }
                        .buttonStyle(.plain).foregroundStyle(Theme.acc)
                }
            }
        }
        .font(.system(size: 13))
        .background(Theme.inset, in: .rect(cornerRadius: 14))
    }

    private func infoRow<V: View>(_ title: String, @ViewBuilder _ content: () -> V) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(title).foregroundStyle(Theme.fg2).frame(width: 84, alignment: .leading)
            content().frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
    }

    private var tabs: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 4), spacing: 2) {
            ForEach(InspectorTab.allCases) { t in
                let on = tab == t
                Button { animate(Motion.spring) { tab = t } } label: {
                    Text(t.rawValue).font(.system(size: 12, weight: on ? .semibold : .medium)).foregroundStyle(on ? Theme.fg : Theme.fg2)
                        .frame(maxWidth: .infinity).padding(.vertical, 6)
                        .background { if on { Capsule().fill(Theme.card).shadow(color: .black.opacity(0.12), radius: 3, y: 1).matchedGeometryEffect(id: "tab", in: ns) } }
                        .contentShape(.capsule)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(3).background(Theme.fill, in: .rect(cornerRadius: 14))
    }

    private func observe() async {
        detail = nil
        guard let pool = model.pool else { return }
        let id = app.id, company = app.company
        let obs = ValueObservation.tracking { db -> AppDetailData in
            var d = AppDetailData()
            d.description = try String.fetchOne(db, sql: "SELECT description FROM applications WHERE id = ?", arguments: [id])
            d.events = try AppEvent.filter(Column("application_id") == id).order(Column("at")).fetchAll(db)
            d.emails = try EmailRecord.filter(Column("application_id") == id || Column("company") == company).order(Column("id").desc).fetchAll(db)
            d.replies = try Reply.filter(Column("application_id") == id || Column("company") == company).order(Column("received_at").desc).fetchAll(db)
            d.questions = try Question.filter(Column("application_id") == id).fetchAll(db)
            if let r = try Row.fetchOne(db, sql: "SELECT url, plan, updated_at FROM prefill_plans WHERE application_id = ?", arguments: [id]) {
                d.plan = PrefillPlan.parse(url: r["url"], json: r["plan"], updatedAt: r["updated_at"])
            }
            return d
        }
        do { for try await v in obs.values(in: pool) { animate { detail = v } } } catch {}
    }
}

struct EditableText: View {
    let value: String
    var placeholder = ""
    let onCommit: (String) -> Void
    @State private var text = ""
    @FocusState private var focused: Bool
    var body: some View {
        TextField(placeholder, text: $text, axis: .vertical).textFieldStyle(.plain).focused($focused)
            .onAppear { text = value }
            .onChange(of: value) { _, v in if !focused { text = v } }
            .onChange(of: focused) { _, f in if !f && text != value { onCommit(text) } }
            .onSubmit { if text != value { onCommit(text) } }
    }
}

struct InterviewPicker: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let app: Application
    @State private var date = Date()
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Interview date").font(.system(size: 13, weight: .semibold))
            DatePicker("", selection: $date).labelsHidden().datePickerStyle(.graphical)
            HStack {
                if app.interviewAt != nil { Button("Clear") { model.setInterview(app.id, nil); dismiss() }.buttonStyle(.soft).controlSize(.small) }
                Spacer()
                Button("Save") { model.setInterview(app.id, date); dismiss() }.buttonStyle(.primary).controlSize(.small)
            }
        }
        .padding(14).frame(width: 260).onAppear { date = app.interviewDate ?? Calendar.current.date(byAdding: .day, value: 3, to: .now) ?? .now }
    }
}

// MARK: Tabs

struct MarkdownLite: View {
    let text: String
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(text.split(separator: "\n", omittingEmptySubsequences: false).enumerated()), id: \.offset) { _, line in
                let l = String(line)
                if l.hasPrefix("# ") { Text(l.dropFirst(2)).font(.system(size: 16, weight: .bold)) }
                else if l.hasPrefix("## ") { Text(l.dropFirst(3)).font(.system(size: 13.5, weight: .semibold)).padding(.top, 6) }
                else if l.hasPrefix("- ") { HStack(alignment: .top, spacing: 6) { Text("•"); Text(LocalizedStringKey(String(l.dropFirst(2)))) } }
                else if l.trimmingCharacters(in: .whitespaces).isEmpty { Color.clear.frame(height: 2) }
                else { Text(LocalizedStringKey(l)) }
            }
        }
        .font(.system(size: 13)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct TabSkeleton: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 10) { ForEach(0..<5, id: \.self) { _ in Text("Loading placeholder text that stands in for the real content").frame(maxWidth: .infinity, alignment: .leading) } }
            .font(.system(size: 13)).skeleton(true)
    }
}

struct PostingTab: View {
    let app: Application
    let detail: AppDetailData?
    var body: some View {
        if let detail {
            if let d = detail.description, !d.isEmpty { MarkdownLite(text: d) }
            else { EmptyState(symbol: "doc.text", title: "No posting text", message: "The pipeline didn't save the job description for this one.").frame(height: 180) }
        } else { TabSkeleton() }
    }
}

struct ResumeTab: View {
    @Environment(AppModel.self) private var model
    let app: Application
    @State private var changes: String?
    @State private var loaded = false
    var body: some View {
        let path = model.paths.appFile(app, app.resumeFile)
        VStack(alignment: .leading, spacing: 12) {
            if let path, FileManager.default.fileExists(atPath: path) {
                PDFKitView(url: URL(fileURLWithPath: path)).frame(height: 440).clipShape(.rect(cornerRadius: 10)).overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.line))
                HStack { Button("Open in Preview") { Opener.openFile(path) }.buttonStyle(.soft).controlSize(.small); Button("Show in Finder") { Opener.reveal(path) }.buttonStyle(.soft).controlSize(.small) }
            } else if app.resumeFile == nil {
                EmptyState(symbol: "doc", title: "No resume yet", message: "The pipeline tailors a resume once a posting is accepted.").frame(height: 180)
            } else { EmptyState(symbol: "doc.questionmark", title: "File not found", message: path ?? "").frame(height: 180) }
            if let changes { SectionLabel("What was changed"); MarkdownLite(text: changes) }
        }
        .task(id: app.id) { changes = await FileText.read(model.paths.appFile(app, "changes.md")); loaded = true }
    }
}

struct LetterTab: View {
    @Environment(AppModel.self) private var model
    let app: Application
    @State private var text: String?
    var body: some View {
        let path = model.paths.appFile(app, app.letterFile)
        VStack(alignment: .leading, spacing: 12) {
            if let path, path.hasSuffix(".pdf"), FileManager.default.fileExists(atPath: path) {
                PDFKitView(url: URL(fileURLWithPath: path)).frame(height: 440).clipShape(.rect(cornerRadius: 10)).overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.line))
                Button("Open in Preview") { Opener.openFile(path) }.buttonStyle(.soft).controlSize(.small)
            } else if let text { Text(text).font(.system(size: 13)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
            else { EmptyState(symbol: "envelope", title: "No cover letter", message: "Nothing was written for this application.").frame(height: 180) }
        }
        .task(id: app.id) { text = await FileText.read(model.paths.appFile(app, "cover-letter.txt")) }
    }
}

struct FormTab: View {
    @Environment(AppModel.self) private var model
    let app: Application
    let detail: AppDetailData?
    @State private var record: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let record { MarkdownLite(text: record) }
            else if let plan = detail?.plan, !plan.fields.isEmpty {
                SectionLabel("Pre-fill plan · \(plan.fields.count) fields")
                ForEach(plan.fields) { f in
                    VStack(alignment: .leading, spacing: 1) { Text(f.label).font(.system(size: 12)).foregroundStyle(Theme.fg2); Text(f.value).font(.system(size: 13)) }
                    HRule()
                }
            } else if detail == nil { TabSkeleton() }
            else { EmptyState(symbol: "list.bullet.rectangle", title: "No form record", message: "What was entered on each page is saved once the pipeline fills the form.").frame(height: 180) }
        }
        .task(id: app.id) { record = await FileText.read(model.paths.appFile(app, "application-record.md")) }
    }
}

struct ShotsTab: View {
    @Environment(AppModel.self) private var model
    let app: Application
    @State private var images: [(String, NSImage)]?
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let images {
                if images.isEmpty { EmptyState(symbol: "photo", title: "No screenshots", message: "Filled-form and confirmation screenshots appear here after the form step.").frame(height: 180) }
                ForEach(images, id: \.0) { name, img in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(name).font(.system(size: 12)).foregroundStyle(Theme.fg2)
                        Image(nsImage: img).resizable().scaledToFit().clipShape(.rect(cornerRadius: 10)).overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.line))
                    }
                }
            } else { RoundedRectangle(cornerRadius: 10).fill(Theme.fill).frame(height: 200).skeleton(true) }
        }
        .task(id: app.id) {
            images = nil
            var out: [(String, NSImage)] = []
            for name in ["filled.png", "confirmation.png"] {
                if let p = model.paths.appFile(app, name), let img = await FileText.image(p) { out.append((name, img)) }
            }
            animate { images = out }
        }
    }
}

struct TimelineTab: View {
    let detail: AppDetailData?
    var body: some View {
        if let events = detail?.events {
            if events.isEmpty { EmptyState(symbol: "clock", title: "Nothing yet", message: "Events appear here as the pipeline works on this application.").frame(height: 180) }
            else {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(events.enumerated()), id: \.element.id) { i, e in
                        HStack(alignment: .top, spacing: 12) {
                            VStack(spacing: 0) {
                                Circle().fill(color(e)).frame(width: 10, height: 10).padding(.top, 4)
                                if i < events.count - 1 { Rectangle().fill(Theme.line).frame(width: 1).frame(maxHeight: .infinity) }
                            }
                            VStack(alignment: .leading, spacing: 1) {
                                HStack { Text(e.title).font(.system(size: 13, weight: .semibold)); Spacer(); Text(e.date.map(Fmt.interviewShort) ?? "").font(.system(size: 12)).foregroundStyle(Theme.fg2) }
                                if let d = e.detail, !d.isEmpty { Text(d).font(.system(size: 12.5)).foregroundStyle(Theme.fg2).fixedSize(horizontal: false, vertical: true) }
                            }
                            .padding(.bottom, 12)
                        }
                        .transition(.opacity.combined(with: .move(edge: .top)))
                    }
                }
            }
        } else { TabSkeleton() }
    }
    private func color(_ e: AppEvent) -> Color {
        switch e.kind {
        case "reply", "interview": Color(light: Color(hex: 0xAF52DE), dark: Color(hex: 0xBF5AF2))
        case "error": .red
        case "queued": .orange
        case "skipped": .gray
        default: .green
        }
    }
}

struct EmailsTab: View {
    @Environment(AppModel.self) private var model
    let app: Application
    let detail: AppDetailData?
    var body: some View {
        if let d = detail {
            if d.replies.isEmpty && d.emails.isEmpty {
                EmptyState(symbol: "envelope", title: "No emails", message: "Replies and sent emails for \(app.company) show up here.").frame(height: 180)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(d.replies) { r in
                        HStack(alignment: .top, spacing: 10) {
                            Pill(text: r.categoryLabel, fg: ReplyStyle.colors(r.category).0, bg: ReplyStyle.colors(r.category).1)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(r.subject ?? "").font(.system(size: 13, weight: .semibold)); Text(r.fromAddr ?? "").font(.system(size: 12)).foregroundStyle(Theme.fg2)
                            }
                            Spacer(); Text(r.received.map(Fmt.dayMonth) ?? "").font(.system(size: 12)).foregroundStyle(Theme.fg2)
                            if r.gmailUrl != nil { Button { Opener.open(r.gmailUrl) } label: { Image(systemName: "arrow.up.right.square") }.buttonStyle(.plain).foregroundStyle(Theme.acc).disabled(!model.online).help("Open in Gmail") }
                        }.padding(.vertical, 8)
                        HRule()
                    }
                    ForEach(d.emails) { e in
                        HStack(alignment: .top, spacing: 10) {
                            Pill(text: e.status.capitalized, fg: e.status == "sent" ? Theme.ok : e.status == "failed" ? Theme.err : Theme.warn, bg: e.status == "sent" ? Theme.okBg : e.status == "failed" ? Theme.errBg : Theme.warnBg)
                            VStack(alignment: .leading, spacing: 1) { Text(e.subject).font(.system(size: 13, weight: .semibold)); Text("To \(e.toAddr)").font(.system(size: 12)).foregroundStyle(Theme.fg2) }
                            Spacer(); Text(e.sentAt.flatMap(Fmt.date).map(Fmt.dayMonth) ?? "").font(.system(size: 12)).foregroundStyle(Theme.fg2)
                        }.padding(.vertical, 8)
                        HRule()
                    }
                }
            }
        } else { TabSkeleton() }
    }
}

struct NotesTab: View {
    @Environment(AppModel.self) private var model
    let app: Application
    @State private var text = ""
    @State private var saved = false
    @State private var pending = false
    @State private var original = ""
    @State private var task: Task<Void, Never>?
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextEditor(text: $text).font(.system(size: 13)).scrollContentBackground(.hidden).padding(8).frame(minHeight: 180)
                .background(Theme.inset, in: .rect(cornerRadius: 12))
                .overlay(alignment: .topLeading) { if text.isEmpty { Text("Recruiter name, interview prep, anything you want to remember…").font(.system(size: 13)).foregroundStyle(Theme.fg2).padding(14).allowsHitTesting(false) } }
            HStack(spacing: 5) {
                Image(systemName: "checkmark.circle").opacity(saved ? 1 : 0).foregroundStyle(Theme.ok)
                Text(saved ? "Saved" : "Saves as you type").foregroundStyle(Theme.fg2)
            }.font(.system(size: 11.5)).animation(Motion.a(.smooth), value: saved)
        }
        .onAppear { text = app.notes ?? ""; original = text }
        .onChange(of: app.id) { _, _ in task?.cancel(); text = app.notes ?? ""; original = text; pending = false }
        .onChange(of: text) { _, v in
            guard v != (app.notes ?? "") else { return }
            saved = false
            pending = true
            task?.cancel()
            let id = app.id, undo = original
            task = Task {
                try? await Task.sleep(for: .seconds(0.8)); guard !Task.isCancelled else { return }
                model.setNotes(id, v, undoTo: undo); saved = true; pending = false
            }
        }
        // Undo (or the pipeline) changed the note: show it, unless the user is mid-edit.
        .onChange(of: app.notes) { _, v in if !pending, (v ?? "") != text { text = v ?? "" } }
        .onDisappear { if text != (app.notes ?? "") { task?.cancel(); model.setNotes(app.id, text, undoTo: original) } }
    }
}

extension Fmt {
    static func interviewShort(_ d: Date) -> String { "\(dayMonth(d)), \(time(d))" }
}
