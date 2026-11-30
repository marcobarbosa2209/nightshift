import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        ZStack {
            NavigationSplitView {
                SidebarView()
                    .navigationSplitViewColumnWidth(min: 200, ideal: 228, max: 260)
            } detail: {
                VStack(spacing: 0) {
                    BannerStack()
                    DetailRouter()
                }
                .background(Theme.win)
            }
            .toolbar(model.focus != nil ? .hidden : .automatic, for: .windowToolbar)
            .searchable(text: $model.search, placement: .toolbar, prompt: model.screen.searchPrompt)
            .toolbar {
                ToolbarItem(placement: .primaryAction) { RunNowToolbarButton() }
            }
            // While Focus mode covers the window, the screens underneath must not take keys, shortcuts or VoiceOver.
            .disabled(model.focus != nil)
            .accessibilityHidden(model.focus != nil)

            if model.focus != nil {
                FocusView()
                    .transition(.opacity.combined(with: .scale(scale: 0.985)))
                    .zIndex(2)
            }
        }
        .overlay(alignment: .bottom) { ToastHost().padding(.bottom, 18) }
        .sheet(isPresented: $model.showRunSheet) { RunNowSheet() }
        .background(Theme.win)
        .onChange(of: model.screen) { _, _ in model.search = "" }
        .animation(Motion.a(.smooth(duration: 0.35)), value: model.focus != nil)
    }
}

extension Screen {
    var searchPrompt: String {
        switch self {
        case .applications: "Company, role, notes"
        case .todo: "Filter to-dos"
        default: "Search"
        }
    }
}

struct DetailRouter: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        Group {
            if case .failed(let problem) = model.phase {
                DBErrorView(problem: problem).transition(.opacity)
            } else {
                switch model.screen {
                case .today: TodayView()
                case .todo: TodoView()
                case .applications: ApplicationsView()
                case .runs: RunsView()
                case .discovery: DiscoveryView()
                case .replies: RepliesView()
                case .emails: EmailsView()
                case .companies: CompaniesView()
                case .stats: StatsView()
                case .settings: SettingsView()
                }
            }
        }
        .id(model.screen)
        // The old screen leaves fast and the new one fades in just after, so the two never show through each other.
        .transition(.asymmetric(insertion: .opacity.animation(Motion.a(.smooth(duration: 0.24).delay(0.06))),
                                removal: .opacity.animation(Motion.a(.easeOut(duration: 0.08)))))
        .animation(Motion.a(.smooth(duration: 0.28)), value: model.screen)
        .navigationTitle(model.screen.title)
    }
}

struct RunNowToolbarButton: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        if model.screen == .todo, !model.todos.isEmpty {
            Button { model.startFocus(from: model.selectedTodoID) } label: {
                HStack(spacing: 6) { Text("Focus mode"); Kbd(text: "F", onPrimary: true) }
            }
            .buttonStyle(.primary).help("Start Focus mode (F in the list)")
        } else if let run = model.runningRun {
            Button { model.showRunSheet = true } label: {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.triangle.2.circlepath").symbolEffect(.rotate, isActive: true)
                    Text(run.progressValue?.label ?? "Running…").lineLimit(1)
                }
            }
            .buttonStyle(.soft)
        } else {
            Button { model.showRunSheet = true } label: { Label("Run now…", systemImage: "play.fill").labelStyle(.titleAndIcon) }
                .buttonStyle(.soft).disabled(!model.online).help(model.online ? "Run the pipeline now" : "You're offline")
        }
    }
}

// MARK: Banners / toasts / error state

struct BannerStack: View {
    @Environment(AppModel.self) private var model
    private var failedRun: Run? {
        guard let run = model.lastRun, run.status == "failed", model.screen != .runs,
              Date().timeIntervalSince(run.ended ?? run.started ?? .now) < 36 * 3600 else { return nil }
        return run
    }
    private var exportFailed: Bool { if case .failed = model.exporter.state { return true }; return false }
    private var showsAny: Bool { !model.online || exportFailed || failedRun != nil || model.runner.error != nil }

    var body: some View {
        VStack(spacing: 8) {
            if !model.online {
                Banner(kind: .warning, symbol: "wifi.slash", title: "You're offline",
                       message: "Running the pipeline and opening links are paused. Everything else works.")
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            if case .failed(let msg) = model.exporter.state {
                Banner(kind: .error, symbol: "exclamationmark.triangle", title: "Couldn't update tracker.xlsx", message: msg.isEmpty ? "The export command failed." : msg,
                       actionTitle: "Retry") { model.exporter.retry() }
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            if let run = failedRun {
                Banner(kind: .error, symbol: "xmark.octagon", title: "The last run failed", message: run.error ?? "Open the run for the log.",
                       actionTitle: "View run") { model.selectedRunID = run.id; model.go(.runs) }
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            if let e = model.runner.error {
                Banner(kind: .error, symbol: "exclamationmark.triangle", title: "Couldn't run the pipeline", message: e,
                       actionTitle: "Dismiss") { model.runner.error = nil }
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, showsAny ? 10 : 0)
        .padding(.bottom, showsAny ? 2 : 0)
        .animation(Motion.a(.smooth), value: model.online)
        .animation(Motion.a(.smooth), value: model.exporter.state)
        .animation(Motion.a(.smooth), value: model.runner.error)
    }
}

struct ToastHost: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        VStack(spacing: 8) {
            ForEach(model.toasts) { t in
                HStack(spacing: 10) {
                    Image(systemName: t.kind == .error ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(t.kind == .error ? Theme.err : Theme.ok)
                    Text(t.message).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.fg).lineLimit(2)
                    if let title = t.actionTitle, let action = t.action {
                        Button(title) { action(); model.dismissToast(t.id) }.buttonStyle(.plain).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.acc)
                    }
                    Button { model.dismissToast(t.id) } label: { Image(systemName: "xmark").font(.system(size: 10, weight: .bold)) }
                        .buttonStyle(.plain).foregroundStyle(Theme.fg2).accessibilityLabel("Dismiss")
                }
                .padding(.horizontal, 16).padding(.vertical, 10)
                .glassEffect(.regular, in: .capsule)
                .shadow(color: .black.opacity(0.15), radius: 12, y: 4)
                .transition(.move(edge: .bottom).combined(with: .opacity).combined(with: .scale(scale: 0.95)))
            }
        }
        .frame(maxWidth: 560)
        .animation(Motion.a(.snappy), value: model.toasts.count)
    }
}

struct DBErrorView: View {
    @Environment(AppModel.self) private var model
    let problem: DBProblem
    var body: some View {
        let missing: Bool = { if case .missing = problem { return true }; return false }()
        VStack(spacing: 16) {
            EmptyState(symbol: missing ? "shippingbox" : "exclamationmark.triangle", title: missing ? "Set up the pipeline" : problem.title,
                       message: problem.message, tint: missing ? Theme.acc : Theme.warn, fill: false)  // hug the text, buttons right under it
            HStack {
                Button("Try again") { model.reconnect() }.buttonStyle(.primary)
                Button("Choose folder…") { model.go(.settings) }.buttonStyle(.soft)
                Button("Show in Finder") { Opener.openFolder(model.paths.root) }.buttonStyle(.soft)
            }
            Text("Checking again every few seconds. The app picks the database up as soon as it appears.")
                .font(.system(size: 12)).foregroundStyle(Theme.fg2).padding(.bottom, 40)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
