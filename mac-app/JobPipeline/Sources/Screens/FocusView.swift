import SwiftUI

struct FocusView: View {
    @Environment(AppModel.self) private var model
    @State private var plan: PrefillPlan?
    @State private var direction: Edge = .trailing
    @FocusState private var focused: Bool

    var body: some View {
        let session = model.focus
        let current = model.app(session?.current)
        ZStack {
            Theme.win.ignoresSafeArea()
            VStack(spacing: 0) {
                topBar(session)
                ScrollView {
                    VStack(spacing: 18) {
                        if let a = current, let s = session {
                            card(a)
                                .id(a.id)
                                .transition(.asymmetric(insertion: .move(edge: direction).combined(with: .opacity), removal: .move(edge: direction == .trailing ? .leading : .trailing).combined(with: .opacity)))
                            controls(a)
                            upNext(s)
                            Text("⏎ open · ⌘⏎ done · S skip · L later · esc exit").font(.system(size: 11.5)).foregroundStyle(Theme.fg2).padding(.top, 4)
                        } else {
                            finished(session)
                        }
                    }
                    .frame(maxWidth: 640).padding(.vertical, 28).frame(maxWidth: .infinity)
                }
            }
        }
        .focusable().focused($focused).focusEffectDisabled()
        .onAppear { focused = true }
        .onKeyPress(.return) { if let a = current, !NSEvent.modifierFlags.contains(.command) { open(a) }; return .handled }
        .onExitCommand { model.endFocus() }
        .animation(Motion.a(.smooth(duration: 0.45)), value: session?.current)
    }

    // MARK: Top bar

    private func topBar(_ s: FocusSession?) -> some View {
        let cleared = s?.cleared ?? 0, total = max(1, s?.total ?? 1)
        return HStack(alignment: .center) {
            Button { model.endFocus() } label: { HStack(spacing: 6) { Image(systemName: "chevron.left"); Text("Exit focus"); Kbd(text: "esc") } }
                .buttonStyle(.soft)
            Spacer()
            VStack(spacing: 6) {
                HStack { Text("Focus mode").font(.system(size: 13, weight: .semibold)); Spacer()
                    Text("\(min(cleared + 1, total)) of \(total)").font(.system(size: 13)).foregroundStyle(Theme.fg2).contentTransition(.numericText(value: Double(cleared))) }
                ProgressView(value: Double(cleared), total: Double(total)).tint(Theme.sel)
            }
            .padding(.horizontal, 16).padding(.vertical, 10).frame(width: 360).glassEffect(.regular, in: .rect(cornerRadius: 18))
            Spacer()
            HStack(spacing: 8) {
                ProgressRing(progress: Double(cleared) / Double(total), lineWidth: 3.5, tint: .green).frame(width: 20, height: 20)
                Text("\(cleared) cleared").font(.system(size: 13, weight: .semibold)).contentTransition(.numericText(value: Double(cleared)))
            }
            .padding(.horizontal, 14).padding(.vertical, 9).glassEffect(.regular, in: .capsule)
        }
        .padding(.horizontal, 20).padding(.top, 14)
    }

    // MARK: Card

    private func card(_ a: Application) -> some View {
        let kind = a.todo
        let opened = model.openedIDs.contains(a.id)
        return VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Avatar(name: a.company, size: 56)
                Pill(text: kind.groupTitle.hasSuffix("s") ? String(kind.groupTitle.dropLast()) : kind.groupTitle, fg: Theme.warn, bg: Theme.warnBg, size: 12)
                Pill(text: "\(Fmt.agoText(a.statusUpdatedAt, now: model.now)) · \(a.sourceLabel)", size: 12)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(a.role).font(.system(size: 30, weight: .bold)).fixedSize(horizontal: false, vertical: true)
                Text("\(a.company) · \(a.placeLine)").font(.system(size: 15)).foregroundStyle(Theme.fg2)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(a.todoReason ?? kind.groupTitle).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Theme.warn)
                Text(kind.explanation).font(.system(size: 14)).fixedSize(horizontal: false, vertical: true)
            }
            .padding(16).frame(maxWidth: .infinity, alignment: .leading).background(Theme.warnCardBg.opacity(0.9), in: .rect(cornerRadius: 16))

            if kind == .question, let qs = model.questions[a.id], !qs.isEmpty { QuestionCard(app: a, questions: qs).id(qs.map(\.id)) }
            if kind == .emailApprove { EmailApprovalCard(app: a) }
            else {
                Button { open(a) } label: {
                    HStack(spacing: 10) {
                        Text(opened ? "Opened" : kind.openLabel)
                        if opened { Image(systemName: "checkmark").transition(.scale) } else { Kbd(text: "⏎", onPrimary: true) }
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.primaryLarge).offlineDisabled(model.online)
                .animation(Motion.a(.snappy), value: opened)
                Group {
                    if plan != nil { Text("Pre-fill ready · the extension fills the form when the page opens").foregroundStyle(Theme.ok) }
                    else if !model.online { Text("You're offline. Opening links is paused.").foregroundStyle(Theme.warn) }
                }
                .font(.system(size: 12.5, weight: .semibold)).frame(maxWidth: .infinity)
            }
        }
        .padding(30).card(radius: 28)
        .loadPlan(a.id, into: $plan)
    }

    private func controls(_ a: Application) -> some View {
        GlassEffectContainer(spacing: 10) {
            HStack(spacing: 10) {
                Button { advance(a, action: .done) } label: { HStack(spacing: 6) { Image(systemName: "checkmark"); Text("Done"); Text("⌘⏎").font(.system(size: 11)) } }
                    .buttonStyle(.plain).font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                    .padding(.horizontal, 20).padding(.vertical, 11).background(Color(light: Color(hex: 0x1B7030), dark: Color(hex: 0x248A3D)), in: .capsule)
                    .keyboardShortcut(.return, modifiers: .command)
                Button { advance(a, action: .skip) } label: { HStack(spacing: 6) { Text("Skip"); Kbd(text: "S") } }
                    .buttonStyle(.plain).font(.system(size: 14, weight: .semibold)).padding(.horizontal, 20).padding(.vertical, 11).glassEffect(.regular.interactive(), in: .capsule)
                    .keyboardShortcut("s", modifiers: [])
                Button { advance(a, action: .later) } label: { HStack(spacing: 6) { Text("Later"); Kbd(text: "L") } }
                    .buttonStyle(.plain).font(.system(size: 14, weight: .semibold)).padding(.horizontal, 20).padding(.vertical, 11).glassEffect(.regular.interactive(), in: .capsule)
                    .keyboardShortcut("l", modifiers: [])
            }
        }
    }

    private func upNext(_ s: FocusSession) -> some View {
        let next = s.queue.dropFirst(s.index + 1).prefix(3).compactMap { model.app($0) }
        return Group {
            if !next.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    SectionLabel("Up next").padding(.bottom, 4)
                    ForEach(next) { n in
                        HStack(spacing: 12) {
                            Avatar(name: n.company, size: 32)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(n.role).font(.system(size: 13, weight: .semibold))
                                Text("\(n.company) · \(n.todoReason ?? "")").font(.system(size: 12)).foregroundStyle(Theme.fg2).lineLimit(1)
                            }
                            Spacer()
                            Text(Fmt.age(n.statusUpdatedAt, now: model.now)).font(.system(size: 12)).foregroundStyle(Theme.fg2)
                        }
                        .padding(.vertical, 5)
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                    }
                }
                .padding(20).frame(maxWidth: .infinity, alignment: .leading).background(Theme.inset, in: .rect(cornerRadius: 20))
            }
        }
    }

    private func finished(_ s: FocusSession?) -> some View {
        VStack(spacing: 16) {
            EmptyState(symbol: "checkmark.seal", title: "All clear", message: (s?.cleared ?? 0) > 0 ? "You cleared \(s?.cleared ?? 0) \(s?.cleared == 1 ? "item" : "items"). Nice and calm." : "Nothing is waiting for you.", tint: Theme.ok, bounce: true)
                .frame(height: 260)
            Button("Back to To-do") { model.endFocus(); model.go(.todo) }.buttonStyle(.primary)
        }
        .transition(.opacity.combined(with: .scale(scale: 0.96)))
    }

    // MARK: Actions

    enum Action { case done, skip, later }

    private func advance(_ a: Application, action: Action) {
        guard var s = model.focus else { return }
        direction = .trailing
        switch action {
        case .done: model.markSubmitted([a.id]); s.queue.remove(at: s.index); s.cleared += 1
        case .skip: model.markSkipped([a.id]); s.queue.remove(at: s.index); s.cleared += 1
        case .later:
            let id = s.queue.remove(at: s.index); s.queue.append(id)
        }
        if s.index >= s.queue.count { s.index = 0 }
        animate(.smooth(duration: 0.45)) { model.focus = s }
    }

    private func open(_ a: Application) {
        guard model.online else { model.toast("You're offline. Links open once you're back online.", kind: .error); return }
        Opener.open(a.applyUrl ?? a.postingUrl)
        animate { _ = model.openedIDs.insert(a.id) }
    }
}
