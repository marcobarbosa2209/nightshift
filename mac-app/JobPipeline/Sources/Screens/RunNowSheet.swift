import SwiftUI

struct RunNowSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var options = RunOptions()
    @State private var confirmLive = false
    @State private var boards = 0

    private var running: Bool { model.runner.isBusy || model.runningRun != nil }

    var body: some View {
        ZStack {
            if running { progressView.transition(.opacity.combined(with: .scale(scale: 0.98))) }
            else { form.transition(.opacity.combined(with: .scale(scale: 1.02))) }
        }
        .frame(width: 540)
        .background(.regularMaterial)
        .animation(Motion.a(Motion.spring), value: running)
        .task { boards = await countBoards() }
        .confirmationDialog("Switch to a live run?", isPresented: $confirmLive, titleVisibility: .visible) {
            Button("Switch to live run", role: .destructive) { animate { options.live = true } }
            Button("Stay on dry run", role: .cancel) {}
        } message: { Text("A live run submits real applications and sends approved emails. Nothing is undone automatically.") }
        .onExitCommand { dismiss() }
    }

    // MARK: Form

    private var form: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Run now").font(.system(size: 24, weight: .bold))
                Text("Runs the pipeline once, the same way the nightly run does.").font(.system(size: 13)).foregroundStyle(Theme.fg2)
            }
            modeSwitch
            Group {
                if options.live {
                    Text("Live run: submits applications that are complete and checked, and sends emails you approved.").foregroundStyle(Theme.warn)
                } else {
                    Text("Dry run: finds, screens, tailors and fills forms, but never submits or sends anything.").foregroundStyle(Theme.info)
                }
            }
            .font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
            .padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(options.live ? Theme.warnBg : Theme.infoBg, in: .rect(cornerRadius: 14))
            .animation(Motion.a(.smooth), value: options.live)

            HStack(spacing: 12) {
                HStack { Text("Limit"); Spacer()
                    Button { options.limit = max(1, options.limit - 5) } label: { Image(systemName: "minus") }.buttonStyle(.plain).frame(width: 26, height: 26).background(Theme.fill, in: .circle)
                    Text("\(options.limit)").font(.system(size: 14, weight: .semibold)).monospacedDigit().frame(minWidth: 30).contentTransition(.numericText(value: Double(options.limit)))
                    Button { options.limit = min(200, options.limit + 5) } label: { Image(systemName: "plus") }.buttonStyle(.plain).frame(width: 26, height: 26).background(Theme.fill, in: .circle)
                }
                .padding(12).background(Theme.card, in: .rect(cornerRadius: 14))
                HStack { Text("Discovery time"); Spacer()
                    Picker("", selection: $options.discoverMinutes) { Text("Off").tag(0); Text("10 min").tag(10); Text("20 min").tag(20); Text("30 min").tag(30); Text("60 min").tag(60) }
                        .labelsHidden().pickerStyle(.menu).fixedSize().disabled(!options.sources.contains("discover"))
                }
                .padding(12).background(Theme.card, in: .rect(cornerRadius: 14))
            }
            .animation(Motion.a(.snappy), value: options.limit)

            SectionLabel("Sources").padding(.leading, 4)
            VStack(spacing: 0) {
                sourceRow("ats", "Company ATS boards", "Greenhouse, Lever, Ashby, SmartRecruiters, Workable" + (boards > 0 ? " · \(boards) boards" : ""))
                HRule(); sourceRow("itjobs", "itjobs.pt", "Porto and Braga")
                HRule(); sourceRow("composio", "Indeed, Glassdoor, Google Jobs", composioText)
                HRule(); sourceRow("discover", "Discovery", "Browser agents visit Porto and Braga company sites")
                HRule(); sourceRow("spontaneous", "Spontaneous emails", "Drafted for your approval · at most 5")
            }
            .background(Theme.card, in: .rect(cornerRadius: 14))
            Text("LinkedIn is never automated and can't be turned on.").font(.system(size: 12)).foregroundStyle(Theme.fg2).padding(.leading, 4)

            VStack(alignment: .leading, spacing: 6) {
                Text("Only this posting URL (optional)").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.fg2)
                TextField("https://…", text: $options.onlyURL).textFieldStyle(.roundedBorder)
            }

            if !model.online { Banner(kind: .warning, symbol: "wifi.slash", title: "You're offline", message: "The pipeline needs the network to find and apply. Try again once you're back online.") }
            if let e = model.runner.error { Banner(kind: .error, symbol: "exclamationmark.triangle", title: "Couldn't start", message: e) }

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(.soft).keyboardShortcut(.cancelAction)
                Button(options.live ? "Start live run" : "Start dry run") { model.runner.start(options) }
                    .buttonStyle(.primary).keyboardShortcut(.defaultAction)
                    .disabled(!model.online || options.sources.isEmpty)
            }
        }
        .padding(26)
    }

    private var composioText: String {
        var s = "Through Composio · \(model.kvValue("composio.calls", as: Int.self) ?? 3) calls"
        if let q = model.kvDict("composio.quota"), let first = q.values.compactMap({ $0 as? [String: Any] }).first, let r = first["remaining"] as? Int { s += " · \(r) left this month" }
        return s
    }

    private var modeSwitch: some View {
        LensPicker(items: [(false, "Dry run"), (true, "Live")], selection: Binding(get: { options.live }, set: { v in if v && !options.live { confirmLive = true } else { options.live = v } }))
            .frame(maxWidth: .infinity)
    }

    private func sourceRow(_ id: String, _ title: String, _ sub: String) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 1) { Text(title).font(.system(size: 13, weight: .semibold)); Text(sub).font(.system(size: 12)).foregroundStyle(Theme.fg2).lineLimit(1) }
            Spacer()
            Toggle("", isOn: Binding(get: { options.sources.contains(id) }, set: { on in if on { options.sources.insert(id) } else { options.sources.remove(id) } }))
                .labelsHidden().toggleStyle(.switch).tint(.green)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
    }

    private func countBoards() async -> Int {
        let path = model.paths.companies
        return await Task.detached { (try? String(contentsOfFile: path, encoding: .utf8))?.split(separator: "\n").filter { $0.hasPrefix("- name:") }.count ?? 0 }.value
    }

    // MARK: Progress

    private var progressView: some View {
        let run = model.runningRun
        let p = run?.progressValue
        let c = run?.countsValue ?? RunCounts()
        return VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 10) {
                Image(systemName: "arrow.triangle.2.circlepath").font(.system(size: 20)).foregroundStyle(Theme.acc).symbolEffect(.rotate, isActive: true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.runner.state == .stopping ? "Stopping…" : (options.live || run?.isLive == true ? "Live run in progress" : "Dry run in progress")).font(.system(size: 20, weight: .bold))
                    Text(model.runner.state == .starting && run == nil ? "Starting the pipeline…" : "Started \(Fmt.time(run?.started ?? .now))").font(.system(size: 13)).foregroundStyle(Theme.fg2)
                }
            }
            VStack(alignment: .leading, spacing: 10) {
                HStack { Text(p?.label ?? "Warming up…").font(.system(size: 14, weight: .semibold)); Spacer()
                    if let d = p?.done, let t = p?.total { Text("\(d) of \(t)").font(.system(size: 13)).foregroundStyle(Theme.fg2).monospacedDigit().contentTransition(.numericText(value: Double(d))) } }
                if let f = p?.fraction { ProgressView(value: f).tint(Theme.sel) } else { ProgressView().progressViewStyle(.linear).tint(Theme.sel) }
                if let cur = p?.current { Text(cur).font(.system(size: 12.5)).foregroundStyle(Theme.fg2).lineLimit(2) }
                if let step = p?.step { Pill(text: step.capitalized) }
            }
            .padding(16).background(Theme.card, in: .rect(cornerRadius: 14)).animation(Motion.a(.smooth), value: p?.fraction)
            if run != nil {
                HStack(spacing: 10) { mini(c.fetched, "fetched"); mini(c.accepted, "accepted"); mini(c.submitted, "submitted"); mini(c.queued, "queued") }
            }
            if let e = model.runner.error { Banner(kind: .error, symbol: "exclamationmark.triangle", title: "The run ended with an error", message: e) }
            HStack {
                Button("Hide") { dismiss() }.buttonStyle(.soft)
                Spacer()
                if run != nil { Button("View run") { model.selectedRunID = run?.id; model.go(.runs); dismiss() }.buttonStyle(.soft) }
                Button("Stop") { model.runner.stop() }.buttonStyle(.primary).disabled(model.runner.state == .stopping)
            }
        }
        .padding(26)
    }

    private func mini(_ n: Int, _ s: String) -> some View {
        VStack(alignment: .leading, spacing: 1) { Text("\(n)").font(.system(size: 20, weight: .bold, design: .rounded)).monospacedDigit().contentTransition(.numericText(value: Double(n))); Text(s).font(.system(size: 12)).foregroundStyle(Theme.fg2) }
            .padding(12).frame(maxWidth: .infinity, alignment: .leading).tile()
    }
}

