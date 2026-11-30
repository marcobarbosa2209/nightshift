import GRDB
import SwiftUI

// MARK: Note popover

struct NotePopover: View {
    let title: String
    let placeholder: String
    let confirm: String
    var tint: Bool = true
    let onConfirm: (String) -> Void
    @State private var text = ""
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.system(size: 13, weight: .semibold))
            TextField(placeholder, text: $text, axis: .vertical).lineLimit(2...4).textFieldStyle(.roundedBorder).frame(width: 260)
                .onSubmit { onConfirm(text); dismiss() }
            HStack { Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(.soft).controlSize(.small)
                Button(confirm) { onConfirm(text); dismiss() }.buttonStyle(.primary).controlSize(.small)
            }
        }
        .padding(14)
    }
}

// MARK: Question card

struct QuestionCard: View {
    @Environment(AppModel.self) private var model
    let app: Application
    var questions: [Question]
    @State private var answers: [Int64: String] = [:]
    @State private var save = true
    @State private var justSaved = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(questions) { q in
                VStack(alignment: .leading, spacing: 8) {
                    Text("\(Text(q.label).font(.system(size: 13.5, weight: .semibold)))\(Text(q.required ? "  (required)" : "").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.err))")
                        .fixedSize(horizontal: false, vertical: true)
                    input(q)
                }
            }
            Toggle(isOn: $save) { Text("Save as a standard answer, so the pipeline knows it next time").font(.system(size: 13)) }
                .toggleStyle(.checkbox)
            HStack {
                Button { saveAll() } label: {
                    HStack(spacing: 6) {
                        if justSaved { Image(systemName: "checkmark").transition(.scale) }
                        Text(justSaved ? "Saved" : "Save answer and update pre-fill")
                    }
                }
                .buttonStyle(.primary).disabled(!canSave)
                if justSaved { Text("The pipeline picks it up on its next pass.").font(.system(size: 12)).foregroundStyle(Theme.fg2).transition(.opacity) }
            }
            .animation(Motion.a(.snappy), value: justSaved)
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.fill.opacity(0.7), in: .rect(cornerRadius: 16))
        .onAppear { for q in questions { if let a = q.answer, let id = q.id { answers[id] = a } } }
    }

    private var canSave: Bool {
        questions.allSatisfy { q in !q.required || !(answers[q.id ?? -1] ?? q.answer ?? "").trimmingCharacters(in: .whitespaces).isEmpty }
            && questions.contains { q in (answers[q.id ?? -1] ?? "") != (q.answer ?? "") && !(answers[q.id ?? -1] ?? "").isEmpty }
    }

    @ViewBuilder private func input(_ q: Question) -> some View {
        let id = q.id ?? -1
        let binding = Binding(get: { answers[id] ?? "" }, set: { answers[id] = $0; justSaved = false })
        switch q.kind {
        case "single", "yesno":
            FlowLayout(spacing: 8) {
                ForEach(q.choices, id: \.self) { opt in
                    let on = binding.wrappedValue == opt
                    Button { binding.wrappedValue = opt } label: {
                        HStack(spacing: 7) {
                            Image(systemName: on ? "largecircle.fill.circle" : "circle").foregroundStyle(on ? Theme.sel : Theme.fg2).contentTransition(.symbolEffect(.replace))
                            Text(opt).font(.system(size: 13))
                        }
                        .padding(.horizontal, 12).padding(.vertical, 7).background(Theme.card, in: .capsule)
                    }
                    .buttonStyle(.plain)
                }
            }
            .animation(Motion.a(.snappy), value: binding.wrappedValue)
        case "multi":
            FlowLayout(spacing: 8) {
                ForEach(q.optionList, id: \.self) { opt in
                    let sel = Set(binding.wrappedValue.split(separator: "|").map(String.init))
                    Toggle(opt, isOn: Binding(get: { sel.contains(opt) }, set: { on in
                        var s = sel; if on { s.insert(opt) } else { s.remove(opt) }
                        binding.wrappedValue = q.optionList.filter { s.contains($0) }.joined(separator: "|")
                    })).toggleStyle(.checkbox)
                }
            }
        case "textarea":
            TextEditor(text: binding).font(.system(size: 13)).frame(minHeight: 80).scrollContentBackground(.hidden).padding(6).background(Theme.card, in: .rect(cornerRadius: 10))
        default:
            TextField(q.kind == "number" ? "Number" : q.kind == "date" ? "YYYY-MM-DD" : "Your answer", text: binding).textFieldStyle(.roundedBorder)
        }
    }

    private func saveAll() {
        for q in questions {
            if let id = q.id, let a = answers[id], !a.isEmpty, a != (q.answer ?? "") { model.answer(q, text: a, saveAsStandard: save) }
        }
        justSaved = true
    }
}

// MARK: Email approval

struct EmailApprovalCard: View {
    @Environment(AppModel.self) private var model
    let app: Application
    @State private var email: EmailRecord?
    @State private var loaded = false
    @State private var editing = false
    @State private var subject = ""
    @State private var emailBody = ""
    @State private var confirm = false

    private var decision: String? {
        guard let e = email?.id, let d = model.kvDict("app.email_decisions")?[String(e)] as? [String: Any] else { return nil }
        return d["action"] as? String
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !loaded {
                Text("Loading the draft…").skeleton(true).frame(height: 120)
            } else if let e = email {
                row("To", e.toAddr)
                if editing { TextField("Subject", text: $subject).textFieldStyle(.roundedBorder) } else { row("Subject", subject) }
                if editing {
                    TextEditor(text: $emailBody).font(.system(size: 13)).frame(minHeight: 160).scrollContentBackground(.hidden).padding(6).background(Theme.card, in: .rect(cornerRadius: 10))
                } else {
                    Text(emailBody).font(.system(size: 13)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12).background(Theme.card, in: .rect(cornerRadius: 10))
                }
                if let a = e.attachment { Label((a as NSString).lastPathComponent, systemImage: "paperclip").font(.system(size: 12.5)).foregroundStyle(Theme.fg2) }
                if let d = decision {
                    Banner(kind: d == "approve" ? .success : .info, symbol: d == "approve" ? "checkmark.circle" : "trash", title: d == "approve" ? "Approved" : "Discarded",
                           message: d == "approve" ? "The pipeline sends it on its next run." : "It won't be sent.",
                           actionTitle: "Undo") { setDecision(nil) }
                } else {
                    HStack {
                        Button("Approve & send") { confirm = true }.buttonStyle(.primary).offlineDisabled(model.online)
                        Button(editing ? "Done editing" : "Edit") { animate { editing.toggle() } }.buttonStyle(.soft)
                        Button("Discard") { setDecision("discard") }.buttonStyle(.soft).foregroundStyle(Theme.err)
                    }
                }
            } else {
                Text("No draft found for this application.").font(.system(size: 13)).foregroundStyle(Theme.fg2)
            }
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.fill.opacity(0.7), in: .rect(cornerRadius: 16))
        .task(id: app.id) {
            loaded = false
            let id = app.id
            email = (await model.read { db in try EmailRecord.filter(Column("application_id") == id).order(Column("id").desc).fetchOne(db) }) ?? nil
            subject = email?.subject ?? ""; emailBody = email?.body ?? ""
            animate { loaded = true }
        }
        .confirmationDialog("Send this email?", isPresented: $confirm) {
            Button("Approve and send") { setDecision("approve") }
            Button("Cancel", role: .cancel) {}
        } message: { Text("It goes to \(email?.toAddr ?? "") when the pipeline next runs. This can't be recalled.") }
    }

    private func row(_ k: String, _ v: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(k).font(.system(size: 12)).foregroundStyle(Theme.fg2).frame(width: 56, alignment: .leading)
            Text(v).font(.system(size: 13, weight: .medium)).textSelection(.enabled)
        }
    }

    private func setDecision(_ action: String?) {
        guard let e = email?.id else { return }
        var all = model.kvDict("app.email_decisions") ?? [:]
        if let action {
            all[String(e)] = ["action": action, "subject": subject, "body": emailBody, "at": Fmt.iso()]
        } else { all.removeValue(forKey: String(e)) }
        if let data = try? JSONSerialization.data(withJSONObject: all), let s = String(data: data, encoding: .utf8) {
            model.writeKV("app.email_decisions", json: s)
        }
    }
}

// MARK: Drafted answers

struct DraftedAnswers: View {
    let plan: PrefillPlan
    @State private var open = false
    var body: some View {
        DisclosureGroup(isExpanded: $open) {
            VStack(spacing: 0) {
                ForEach(plan.fields) { f in
                    HStack(alignment: .top, spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(f.label).font(.system(size: 12)).foregroundStyle(Theme.fg2)
                            Text(f.value).font(.system(size: 13)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 8)
                        CopyButton(text: f.value)
                    }
                    .padding(.vertical, 7)
                    if f.id != plan.fields.last?.id { HRule() }
                }
            }
            .padding(.top, 6)
        } label: {
            HStack {
                Text("Drafted answers · \(plan.fields.count)").font(.system(size: 13, weight: .semibold))
                Spacer()
                if open { CopyButton(text: plan.fields.map { "\($0.label): \($0.value)" }.joined(separator: "\n")).help("Copy all") }
            }
        }
        .padding(14).background(Theme.fill.opacity(0.7), in: .rect(cornerRadius: 14))
        .animation(Motion.a(.smooth), value: open)
    }
}

// MARK: File chips

struct FileChips: View {
    @Environment(AppModel.self) private var model
    let app: Application
    @State private var preview: PreviewTarget?
    var body: some View {
        let paths = model.paths
        // Three tiles side by side; in a narrow pane they flow into a grid instead of squeezing the titles.
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 128), spacing: 10)], spacing: 10) {
            chip("doc", "Resume", app.resumeFile ?? "Not created", enabled: app.resumeFile != nil) {
                if let p = paths.appFile(app, app.resumeFile) { preview = PreviewTarget(title: "Resume", path: p) }
            }
            chip("envelope", "Cover letter", app.letterFile ?? "Not created", enabled: app.letterFile != nil) {
                if let p = paths.appFile(app, app.letterFile) { preview = PreviewTarget(title: "Cover letter", path: p) }
            }
            chip("folder", "Folder", "Show in Finder", enabled: app.folder != nil) {
                if let p = paths.abs(app.folder) { Opener.reveal(p) }
            }
        }
        .sheet(item: $preview) { PDFPreviewSheet(title: $0.title, path: $0.path) }
    }
    private func chip(_ sym: String, _ title: String, _ sub: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: sym).foregroundStyle(Theme.acc).font(.system(size: 15))
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    Text(sub).font(.system(size: 11.5)).foregroundStyle(Theme.fg2).lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12).padding(.vertical, 10).frame(maxWidth: .infinity).tile()
        }
        .buttonStyle(.plain).disabled(!enabled).opacity(enabled ? 1 : 0.5)
    }
}

// MARK: Plan loader

struct PlanLoader: ViewModifier {
    @Environment(AppModel.self) private var model
    let appID: String
    @Binding var plan: PrefillPlan?
    func body(content: Content) -> some View {
        content.task(id: appID) {
            let id = appID
            plan = (await model.read { db in
                try Row.fetchOne(db, sql: "SELECT url, plan, updated_at FROM prefill_plans WHERE application_id = ?", arguments: [id])
                    .map { PrefillPlan.parse(url: $0["url"], json: $0["plan"], updatedAt: $0["updated_at"]) }
            }) ?? nil
        }
    }
}
extension View { func loadPlan(_ id: String, into plan: Binding<PrefillPlan?>) -> some View { modifier(PlanLoader(appID: id, plan: plan)) } }
