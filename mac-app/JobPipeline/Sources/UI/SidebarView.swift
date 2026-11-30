import SwiftUI

struct SidebarView: View {
    @Environment(AppModel.self) private var model
    /// The list owns its selection (a plain @State binding) and mirrors `model.screen` both ways. A computed
    /// Binding read only inside List isn't observed, so the highlight never followed the current screen.
    @State private var selection: Screen?

    var body: some View {
        List(selection: $selection) {
            // ForEach tags each row with its Screen, the documented way for List selection to match rows.
            Section("Pipeline") {
                ForEach([Screen.today, .todo, .applications, .runs], id: \.self) { row($0) }
            }
            Section("Explore") {
                ForEach([Screen.discovery, .replies, .emails, .companies, .stats], id: \.self) { row($0) }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom, spacing: 0) { footer }
        .onAppear { selection = Self.sidebarValue(model.screen) }
        .onChange(of: model.screen) { _, s in
            let v = Self.sidebarValue(s)
            if selection != v { selection = v }
        }
        .onChange(of: selection) { _, s in
            if let s, s != model.screen { model.go(s) }
        }
    }

    private static func sidebarValue(_ s: Screen) -> Screen? { s == .settings ? nil : s }

    @ViewBuilder private func row(_ s: Screen) -> some View {
        Label(s.title, systemImage: s.symbol)
            .badge(badge(s))
    }

    private func badge(_ s: Screen) -> Text? {
        let b = model.badges
        switch s {
        case .todo: return model.todos.isEmpty ? nil : Text("\(model.todoCount)")
        case .applications: return b.appsTotal > 0 ? Text("\(b.appsTotal)") : nil
        case .discovery: return b.discoveryNew > 0 ? Text("\(b.discoveryNew)") : nil
        case .replies: return b.repliesNew > 0 ? Text("\(b.repliesNew) new") : nil
        default: return nil
        }
    }

    private var footer: some View {
        VStack(spacing: 8) {
            Button { model.go(.settings) } label: {
                Label("Settings", systemImage: Screen.settings.symbol).frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(model.screen == .settings ? Theme.sel.opacity(0.18) : .clear, in: .rect(cornerRadius: 8))
                    .foregroundStyle(model.screen == .settings ? Theme.acc : Theme.fg)
            }
            .buttonStyle(.plain)
            ScheduleFooter()
        }
        .padding(.horizontal, 10).padding(.bottom, 10)
    }
}

struct ScheduleFooter: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        let s = model.schedule
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                if model.runningRun != nil {
                    Image(systemName: "arrow.triangle.2.circlepath").font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.acc).symbolEffect(.rotate, isActive: true)
                    Text("Running now").font(.system(size: 12, weight: .semibold))
                } else {
                    Circle().fill(s.enabled ? Color.green : Color.gray).frame(width: 7, height: 7)
                    Text(s.loaded ? (s.enabled ? "Schedule on" : "Schedule off") : "Schedule").font(.system(size: 12, weight: .semibold))
                }
            }
            Text(model.runningRun?.progressValue?.label ?? (s.enabled ? "Next run \(s.nextRunText())" : "Nightly runs are paused"))
                .font(.system(size: 11)).foregroundStyle(Theme.fg2).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10).padding(.vertical, 9)
        .background(Theme.fill, in: .rect(cornerRadius: 12))
        .animation(Motion.a(.smooth), value: s.enabled)
        .skeleton(!s.loaded)
    }
}
