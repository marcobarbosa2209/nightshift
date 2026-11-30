import SwiftUI
import AppKit
import UniformTypeIdentifiers

enum SettingsSection: String, CaseIterable, Identifiable {
    case schedule = "Schedule", searches = "Searches", rules = "Rules", models = "Models", profile = "Profile", integrations = "Integrations", app = "App", paths = "Paths"
    var id: String { rawValue }
}

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var s = SettingsModel()
    @State private var nav: SettingsSection = .schedule

    private var sectionPicker: some View {
        LensPicker(items: SettingsSection.allCases.map { ($0, $0.rawValue) }, selection: $nav, compact: true)
    }
    private var savedNote: some View {
        Text("Saved to rules.yaml, companies.yaml and profile.json").font(.system(size: 12.5)).foregroundStyle(Theme.fg2).lineLimit(1)
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    // Section picker first; the file note sits beside it when there's room and under it when not.
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 16) {
                            sectionPicker
                            Spacer(minLength: 0)
                            savedNote
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            sectionPicker
                            savedNote
                        }
                    }
                    ScheduleSection(s: s).id(SettingsSection.schedule)
                    SearchesSection(s: s).id(SettingsSection.searches)
                    RulesSection(s: s).id(SettingsSection.rules)
                    ModelsSection(s: s).id(SettingsSection.models)
                    ProfileSection(s: s).id(SettingsSection.profile)
                    IntegrationsSection(s: s).id(SettingsSection.integrations)
                    AppSection().id(SettingsSection.app)
                    PathsSection().id(SettingsSection.paths)
                }
                .frame(maxWidth: 820).padding(20).frame(maxWidth: .infinity)
                .skeleton(!s.loaded)
            }
            .onChange(of: nav) { _, v in withAnimation(Motion.a(.smooth)) { proxy.scrollTo(v, anchor: .top) } }
        }
        .navigationSubtitle("Changes are saved as you make them")
        .task { s.model = model; await s.load(model.paths) }
    }
}

// MARK: Building blocks

struct SGroup<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 15, weight: .semibold)).padding(.leading, 4)
            VStack(spacing: 0) { content }.card()
        }
    }
}

struct SRow<Trailing: View>: View {
    let title: String
    var sub: String?
    var subTint: Color = Theme.fg2
    var divider = true
    @ViewBuilder var trailing: Trailing
    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 14) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 13, weight: .semibold))
                    if let sub { Text(sub).font(.system(size: 12)).foregroundStyle(subTint).fixedSize(horizontal: false, vertical: true) }
                }
                // A wider label column so descriptions don't wrap word by word; it still shrinks to 190 when tight.
                .frame(minWidth: 190, maxWidth: 300, alignment: .leading)
                Spacer(minLength: 0)
                trailing
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            if divider { HRule().padding(.leading, 16) }
        }
    }
}

struct StepperField: View {
    @Binding var value: Int
    var range: ClosedRange<Int> = 0...999
    var step = 1
    var body: some View {
        HStack(spacing: 8) {
            Button { value = max(range.lowerBound, value - step) } label: { Image(systemName: "minus") }.buttonStyle(.plain).frame(width: 24, height: 24).background(Theme.fill, in: .circle)
            Text("\(value)").font(.system(size: 13, weight: .semibold)).monospacedDigit().frame(minWidth: 26).contentTransition(.numericText(value: Double(value)))
            Button { value = min(range.upperBound, value + step) } label: { Image(systemName: "plus") }.buttonStyle(.plain).frame(width: 24, height: 24).background(Theme.fill, in: .circle)
        }
        .animation(Motion.a(.snappy), value: value)
    }
}

struct ChipEditor: View {
    let items: [String]
    var placeholder = "Add"
    let onChange: ([String]) -> Void
    @State private var adding = false
    @State private var text = ""
    var body: some View {
        FlowLayout(spacing: 7) {
            ForEach(items, id: \.self) { i in Chip(text: i) { onChange(items.filter { $0 != i }) } }
            Button { adding = true } label: { Text("+ \(placeholder)").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.acc).padding(.horizontal, 10).padding(.vertical, 5).overlay(Capsule().strokeBorder(Theme.acc.opacity(0.4), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))) }
                .buttonStyle(.plain)
                .popover(isPresented: $adding) {
                    HStack { TextField(placeholder, text: $text).textFieldStyle(.roundedBorder).frame(width: 180).onSubmit(commit); Button("Add", action: commit).buttonStyle(.primary).controlSize(.small) }.padding(12)
                }
        }
        .animation(Motion.a(.smooth), value: items)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    private func commit() {
        let t = text.trimmingCharacters(in: .whitespaces)
        if !t.isEmpty && !items.contains(t) { onChange(items + [t]) }
        text = ""; adding = false
    }
}

// MARK: Sections

struct ScheduleSection: View {
    @Environment(AppModel.self) private var model
    let s: SettingsModel
    var body: some View {
        let sc = model.schedule
        SGroup(title: "Schedule") {
            SRow(title: "Run every night", sub: "Managed by launchd. Changes apply from tonight.") {
                Toggle("", isOn: Binding(get: { sc.enabled }, set: { on in Task { await sc.setEnabled(on, paths: model.paths) } })).labelsHidden().toggleStyle(.switch).tint(.green).disabled(sc.busy)
            }
            SRow(title: "Start time") {
                DatePicker("", selection: Binding(get: { Calendar.current.date(bySettingHour: sc.hour, minute: sc.minute, second: 0, of: .now) ?? .now },
                                                  set: { d in let c = Calendar.current.dateComponents([.hour, .minute], from: d); Task { await sc.update(hour: c.hour, minute: c.minute, paths: model.paths) } }), displayedComponents: .hourAndMinute).labelsHidden()
            }
            SRow(title: "Scheduled runs are", sub: "Switching to live asks you to confirm.") {
                ScheduleModePicker()
            }
            SRow(title: "Start Ollama at login", sub: "The nightly run needs it to screen and write.", divider: sc.error != nil) {
                Toggle("", isOn: Binding(get: { s.ollamaAtLogin }, set: { on in Task { await s.setOllamaAtLogin(on) } })).labelsHidden().toggleStyle(.switch).tint(.green)
            }
            if let e = sc.error { Banner(kind: .error, symbol: "exclamationmark.triangle", title: "Schedule problem", message: e).padding(12) }
        }
    }
}

struct ScheduleModePicker: View {
    @Environment(AppModel.self) private var model
    @State private var confirm = false
    var body: some View {
        let sc = model.schedule
        LensPicker(items: [(false, "Dry run"), (true, "Live")], selection: Binding(get: { sc.live }, set: { v in if v && !sc.live { confirm = true } else { Task { await sc.update(live: v, paths: model.paths) } } }), compact: true)
            .confirmationDialog("Make scheduled runs live?", isPresented: $confirm, titleVisibility: .visible) {
                Button("Make live", role: .destructive) { Task { await sc.update(live: true, paths: model.paths) } }
                Button("Keep dry runs", role: .cancel) {}
            } message: { Text("Every night the pipeline will submit applications and send approved emails without asking.") }
    }
}

struct SearchesSection: View {
    @Environment(AppModel.self) private var model
    let s: SettingsModel
    @State private var addingSearch = false
    @State private var term = ""; @State private var loc = ""; @State private var remote = false
    @State private var addingBoard = false
    @State private var bName = ""; @State private var bAts = "greenhouse"; @State private var bSlug = ""
    @State private var showAllBoards = false

    var body: some View {
        SGroup(title: "Searches") {
            SRow(title: "Search terms", sub: "Sent to Indeed, Glassdoor and Google Jobs, one search per row.") {
                FlowLayout(spacing: 7) {
                    ForEach(s.searches) { e in Chip(text: "\(e.term) · \(e.location)\(e.remote ? " · remote" : "")") { s.setSearches(s.searches.filter { $0 != e }) } }
                    Button { addingSearch = true } label: { Text("+ Add").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.acc).padding(.horizontal, 10).padding(.vertical, 5).overlay(Capsule().strokeBorder(Theme.acc.opacity(0.4), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))) }
                        .buttonStyle(.plain)
                        .popover(isPresented: $addingSearch) {
                            VStack(alignment: .leading, spacing: 8) {
                                TextField("Search term", text: $term).textFieldStyle(.roundedBorder); TextField("Location (e.g. Porto, Portugal)", text: $loc).textFieldStyle(.roundedBorder)
                                Toggle("Remote only", isOn: $remote)
                                HStack { Spacer(); Button("Add") { if !term.isEmpty { s.setSearches(s.searches + [SearchEntry(term: term, location: loc, remote: remote)]); term = ""; loc = ""; remote = false; addingSearch = false } }.buttonStyle(.primary).controlSize(.small) }
                            }.padding(12).frame(width: 260)
                        }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            SRow(title: "Posted within") {
                Picker("", selection: Binding(get: { s.hoursOld }, set: { s.setHours($0) })) { Text("24 hours").tag(24); Text("48 hours").tag(48); Text("72 hours").tag(72); Text("1 week").tag(168) }.labelsHidden().fixedSize()
            }
            SRow(title: "Job sites", sub: "Searched through Composio") {
                // Wraps to a second line in a narrow window instead of breaking "Glassdoor" in half.
                FlowLayout(spacing: 14) {
                    ForEach(["indeed", "glassdoor", "google"], id: \.self) { site in
                        Toggle(site.capitalized, isOn: Binding(get: { s.sites.contains(site) }, set: { s.toggleSite(site, $0) })).toggleStyle(.checkbox).fixedSize()
                    }
                    Toggle("LinkedIn · never automated", isOn: .constant(false)).toggleStyle(.checkbox).disabled(true).fixedSize()
                }.font(.system(size: 12.5)).frame(maxWidth: .infinity, alignment: .trailing)
            }
            SRow(title: "Composio calls per night", sub: quotaText, subTint: Theme.warn) { StepperField(value: Binding(get: { s.maxCalls }, set: { s.setMaxCalls($0) }), range: 0...20) }
            VStack(alignment: .leading, spacing: 10) {
                HStack { VStack(alignment: .leading, spacing: 2) { Text("Company ATS boards").font(.system(size: 13, weight: .semibold)); Text("\(s.boards.count) boards in companies.yaml").font(.system(size: 12)).foregroundStyle(Theme.fg2) }
                    Spacer()
                    Button("+ Add board") { addingBoard = true }.buttonStyle(.soft).controlSize(.small).foregroundStyle(Theme.acc)
                        .popover(isPresented: $addingBoard) {
                            VStack(alignment: .leading, spacing: 8) {
                                TextField("Company name", text: $bName).textFieldStyle(.roundedBorder)
                                Picker("ATS", selection: $bAts) { ForEach(["greenhouse", "lever", "ashby", "smartrecruiters", "workable"], id: \.self) { Text($0.capitalized).tag($0) } }
                                TextField("Board slug", text: $bSlug).textFieldStyle(.roundedBorder)
                                HStack { Spacer(); Button("Add") { if !bName.isEmpty && !bSlug.isEmpty { s.addBoard(Board(name: bName, ats: bAts, slug: bSlug)); bName = ""; bSlug = ""; addingBoard = false } }.buttonStyle(.primary).controlSize(.small) }
                            }.padding(12).frame(width: 260)
                        } }
                VStack(spacing: 0) {
                    ForEach(Array((showAllBoards ? s.boards : Array(s.boards.prefix(5))).enumerated()), id: \.element.id) { i, b in
                        HStack { Text(b.name).font(.system(size: 13, weight: .medium)).frame(width: 190, alignment: .leading); Text(b.ats.capitalized).foregroundStyle(Theme.fg2).frame(width: 130, alignment: .leading)
                            Text(b.slug).font(.system(size: 12, design: .monospaced)).foregroundStyle(Theme.fg2); Spacer()
                            Button { s.removeBoard(b) } label: { Image(systemName: "minus.circle") }.buttonStyle(.plain).foregroundStyle(Theme.fg2).accessibilityLabel("Remove \(b.name)") }
                            .font(.system(size: 13)).padding(.horizontal, 12).padding(.vertical, 8).background(i % 2 == 0 ? Theme.inset : .clear)
                            .transition(.opacity.combined(with: .move(edge: .leading)))
                    }
                    if s.boards.count > 5 {
                        Button(showAllBoards ? "Show fewer" : "and \(s.boards.count - 5) more") { animate { showAllBoards.toggle() } }.buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(Theme.acc).padding(10).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }.clipShape(.rect(cornerRadius: 10)).animation(Motion.a(.smooth), value: s.boards)
            }.padding(16)
        }
    }
    private var quotaText: String {
        if let q = model.kvDict("composio.quota"), let first = q.values.compactMap({ $0 as? [String: Any] }).first, let r = first["remaining"] as? Int { return "\(r) of \(first["limit"] as? Int ?? 100) left this month" }
        return "Quota unknown"
    }
}

struct RulesSection: View {
    let s: SettingsModel
    var body: some View {
        SGroup(title: "Rules") {
            SRow(title: "Per company", sub: "Applies unless the company states its own limit") {
                HStack(spacing: 8) {
                    Text("\(s.perRun) per run").padding(.horizontal, 12).padding(.vertical, 5).background(Theme.fill, in: .capsule)
                    StepperField(value: Binding(get: { s.limitCount }, set: { s.setLimit(count: $0) }), range: 1...20)
                    Text("per").foregroundStyle(Theme.fg2)
                    StepperField(value: Binding(get: { s.limitDays }, set: { s.setLimit(days: $0) }), range: 1...365, step: 5)
                    Text("days").foregroundStyle(Theme.fg2)
                }.font(.system(size: 12.5))
            }
            SRow(title: "Spontaneous emails per night", sub: "Never twice to the same address") { StepperField(value: Binding(get: { s.emailMax }, set: { s.setEmailMax($0) }), range: 0...20) }
            SRow(title: "Skip these roles", sub: "Matched in the job title") { ChipEditor(items: s.titleExclude) { s.setTitleExclude($0) } }
            SRow(title: "Allowed locations", sub: "On-site or hybrid roles", divider: false) { ChipEditor(items: s.locationOk) { s.setLocationOk($0) } }
        }
    }
}

struct ModelsSection: View {
    let s: SettingsModel
    var body: some View {
        SGroup(title: "Models") {
            if s.ollamaReachable == false {
                Banner(kind: .warning, symbol: "bolt.slash", title: "Ollama isn't reachable", message: "Start Ollama to see installed models. The list below shows the saved choice only.").padding(12)
            }
            SRow(title: "Screening model", sub: "Accept or skip, with a one-line reason") { picker(s.screenModel) { s.setModel(screen: $0) } }
            SRow(title: "Writing model", sub: "Resumes, cover letters and emails") { picker(s.writeModel) { s.setModel(write: $0) } }
            SRow(title: "Sends a short prompt to both models", sub: s.testResult, divider: false) {
                Button { Task { await s.testModels() } } label: { HStack(spacing: 6) { if s.testing { ProgressView().controlSize(.small) }; Text(s.testing ? "Testing…" : "Test models") } }
                    .buttonStyle(.soft).disabled(s.testing || s.ollamaReachable == false)
            }
        }
    }
    private func picker(_ current: String, _ set: @escaping @MainActor @Sendable (String) -> Void) -> some View {
        let options = Array(Set(s.installed + (current.isEmpty ? [] : [current]))).sorted()
        return Picker("", selection: Binding(get: { current }, set: set)) { if current.isEmpty { Text("Choose…").tag("") }; ForEach(options, id: \.self) { Text($0).tag($0) } }.labelsHidden().fixedSize()
    }
}

struct ProfileSection: View {
    @Environment(AppModel.self) private var model
    @Bindable var s: SettingsModel
    @State private var task: Task<Void, Never>?
    var body: some View {
        SGroup(title: "Profile") {
            VStack(alignment: .leading, spacing: 10) {
                HStack { VStack(alignment: .leading, spacing: 2) { Text("Standard answers").font(.system(size: 13, weight: .semibold)); Text("savedAnswers in profile.json · used to fill forms").font(.system(size: 12)).foregroundStyle(Theme.fg2) }
                    Spacer(); Button("+ Add answer") { animate { s.answers.insert(SavedAnswer(match: "", answer: ""), at: 0) } }.buttonStyle(.soft).controlSize(.small).foregroundStyle(Theme.acc) }
                VStack(spacing: 0) {
                    ForEach($s.answers) { $a in
                        HStack(spacing: 10) {
                            TextField("Question contains…", text: $a.match).textFieldStyle(.plain).frame(width: 230)
                            TextField("Answer", text: $a.answer, axis: .vertical).textFieldStyle(.plain).padding(.horizontal, 8).padding(.vertical, 4).background(Theme.fill, in: .rect(cornerRadius: 8))
                            Button { animate { s.answers.removeAll { $0.id == a.id }; save() } } label: { Image(systemName: "minus.circle") }.buttonStyle(.plain).foregroundStyle(Theme.fg2).accessibilityLabel("Remove answer")
                        }
                        .font(.system(size: 13)).padding(.horizontal, 12).padding(.vertical, 7)
                        .transition(.opacity.combined(with: .move(edge: .leading)))
                    }
                }
                .background(Theme.inset, in: .rect(cornerRadius: 10)).animation(Motion.a(.smooth), value: s.answers.count)
                .onChange(of: s.answers) { _, _ in save() }
            }.padding(16)
            HRule()
            SRow(title: "Skills", sub: "Used for screening and tailoring") { ChipEditor(items: s.skills) { s.skills = $0; s.saveProfile() } }
            SRow(title: "Master resume", sub: "Every tailored resume starts from this one", divider: false) {
                Button("Open master resume") { Opener.openFile(model.paths.masterResume) }.buttonStyle(.soft)
            }
        }
    }
    private func save() { task?.cancel(); task = Task { try? await Task.sleep(for: .seconds(0.8)); guard !Task.isCancelled else { return }; s.saveProfile() } }
}

struct IntegrationsSection: View {
    @Environment(AppModel.self) private var model
    let s: SettingsModel
    @State private var replacing = false
    @State private var key = ""
    @State private var showInstall = false
    var body: some View {
        let quota = model.kvDict("composio.quota")?.values.compactMap { $0 as? [String: Any] }.first
        let rem = quota?["remaining"] as? Int, lim = quota?["limit"] as? Int ?? 100
        let gmail = model.kvDict("gmail"), ext = model.kvDict("extension"), pf = model.kvDict("prefill_server")
        SGroup(title: "Integrations") {
            SRow(title: "Composio API key", sub: "Stored in pipeline/.env") {
                HStack { Pill(text: s.composioKeySet ? "✓ Set" : "Missing", fg: s.composioKeySet ? Theme.ok : Theme.err, bg: s.composioKeySet ? Theme.okBg : Theme.errBg)
                    Button("Replace key…") { replacing = true }.buttonStyle(.soft).sheet(isPresented: $replacing) { keySheet } }
            }
            SRow(title: "Job search quota", sub: rem.map { "\($0) of \(lim) calls left" } ?? "Not reported yet") {
                if let rem { Pill(text: Double(rem) / Double(max(1, lim)) < 0.2 ? "Low" : "OK", fg: Double(rem) / Double(max(1, lim)) < 0.2 ? Theme.warn : Theme.ok, bg: Double(rem) / Double(max(1, lim)) < 0.2 ? Theme.warnBg : Theme.okBg) }
            }
            SRow(title: "Gmail", sub: gmail?["account"] as? String ?? "Not reported yet") { Pill(text: (gmail?["connected"] as? Bool) == true ? "✓ Connected" : "Unknown", fg: (gmail?["connected"] as? Bool) == true ? Theme.ok : Theme.mute, bg: (gmail?["connected"] as? Bool) == true ? Theme.okBg : Theme.muteBg) }
            SRow(title: "Chrome extension", sub: "Fills forms from the pre-fill plans") {
                HStack {
                    let fresh = (ext?["last_ping_at"] as? String).flatMap(Fmt.date).map { model.now.timeIntervalSince($0) < 1800 } ?? false
                    Pill(text: fresh ? "✓ Reachable" : "Not seen", fg: fresh ? Theme.ok : Theme.mute, bg: fresh ? Theme.okBg : Theme.muteBg)
                    Button("Install instructions") { showInstall = true }.buttonStyle(.soft).popover(isPresented: $showInstall) {
                        Text("In Chrome open chrome://extensions, turn on Developer mode, choose Load unpacked and pick\n\(model.paths.pipeline)/extension").font(.system(size: 13)).padding(14).frame(width: 300)
                    }
                }
            }
            SRow(title: "Pre-fill server", sub: "127.0.0.1:\(pf?["port"] as? Int ?? 8765) · serves plans and files", divider: false) {
                HStack {
                    let up = pf?["running"] as? Bool == true
                    Pill(text: up ? "✓ Running" : "Not running", fg: up ? Theme.ok : Theme.err, bg: up ? Theme.okBg : Theme.errBg)
                    Button(up ? "Restart" : "Start") { startPrefill() }.buttonStyle(.soft)
                }
            }
        }
        Text("Secrets in pipeline/.env are never shown here. You can only replace them.").font(.system(size: 12)).foregroundStyle(Theme.fg2).padding(.leading, 4)
    }
    private var keySheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Replace the Composio API key").font(.system(size: 17, weight: .bold))
            SecureField("Paste the new key", text: $key).textFieldStyle(.roundedBorder)
            Text("It's written to pipeline/.env and never displayed.").font(.system(size: 12)).foregroundStyle(Theme.fg2)
            HStack { Spacer(); Button("Cancel") { key = ""; replacing = false }.buttonStyle(.soft)
                Button("Save key") { let k = key; Task { if await s.replaceKey(k) { model.toast("Composio key saved") }; key = ""; replacing = false } }.buttonStyle(.primary).disabled(key.isEmpty) }
        }.padding(22).frame(width: 400)
    }
    private func startPrefill() {
        let p = model.paths
        guard FileManager.default.fileExists(atPath: p.pipeline + "/prefill/server.py") else { model.toast("prefill/server.py wasn't found.", kind: .error); return }
        Task.detached { _ = await Shell.run("/usr/bin/pkill", ["-f", "prefill/server.py"]); _ = await Shell.run(p.python, [p.pipeline + "/prefill/server.py"], cwd: p.pipeline) }
        model.toast("Starting the pre-fill server…")
    }
}

struct AppSection: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        @Bindable var st = model.settings
        SGroup(title: "App") {
            SRow(title: "Launch at login", sub: "Keeps the menu bar badge up to date") {
                Toggle("", isOn: Binding(get: { st.launchAtLogin }, set: { on in do { try st.setLaunchAtLogin(on) } catch { model.toast("Couldn't change launch at login. \(error.localizedDescription)", kind: .error) } })).labelsHidden().toggleStyle(.switch).tint(.green)
            }
            SRow(title: "Morning notification", sub: "After the nightly run, when something needs you") { Toggle("", isOn: $st.morningNotification).labelsHidden().toggleStyle(.switch).tint(.green) }
            SRow(title: "Appearance", divider: false) {
                LensPicker(items: [("system", "System"), ("light", "Light"), ("dark", "Dark")], selection: $st.appearance, compact: true)
            }
        }
    }
}

struct PathsSection: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        SGroup(title: "Paths") {
            SRow(title: "Job search folder", sub: model.paths.root.replacingOccurrences(of: NSHomeDirectory(), with: "~"), divider: false) {
                HStack {
                    Button("Choose…") { choose() }.buttonStyle(.soft)
                    Button("Show in Finder") { Opener.openFolder(model.paths.root) }.buttonStyle(.soft)
                }
            }
        }
        if !model.paths.exists { Banner(kind: .error, symbol: "folder.badge.questionmark", title: "That folder doesn't exist", message: model.paths.root) }
    }
    private func choose() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = false
        p.directoryURL = URL(fileURLWithPath: model.paths.root)
        p.message = "Choose the job-search folder that contains pipeline/"
        if p.runModal() == .OK, let u = p.url {
            model.settings.rootPath = u.path
            model.reconnect()
            Task { await model.schedule.refresh(paths: model.paths) }
        }
    }
}
