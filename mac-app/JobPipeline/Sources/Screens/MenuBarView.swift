import SwiftUI
import AppKit

struct MenuBarLabel: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "briefcase")
            if model.todoCount > 0 { Text("\(model.todoCount)").monospacedDigit() }
        }
    }
}

struct MenuBarView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let next = model.todos.first
        let cleared = model.badges.clearedToday
        let total = model.todoCount + cleared
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "briefcase.fill").font(.system(size: 17)).foregroundStyle(.white)
                    .frame(width: 36, height: 36).background(LinearGradient(colors: [Color(hex: 0x3B8CFF), Color(hex: 0x0A5CCB)], startPoint: .top, endPoint: .bottom), in: .rect(cornerRadius: 9))
                VStack(alignment: .leading, spacing: 1) {
                    Text("Job Pipeline").font(.system(size: 13, weight: .semibold))
                    Text("\(model.todoCount) to-dos · \(cleared) cleared today").font(.system(size: 12)).foregroundStyle(Theme.fg2).contentTransition(.numericText())
                }
                Spacer()
                ProgressRing(progress: total == 0 ? 1 : Double(cleared) / Double(total), lineWidth: 4, tint: model.todoCount == 0 ? Theme.ok : Theme.sel).frame(width: 26, height: 26)
            }
            VStack(alignment: .leading, spacing: 6) {
                SectionLabel("Next to-do")
                if let a = next {
                    HStack(spacing: 10) {
                        Avatar(name: a.company, size: 34)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(a.role).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                            Text("\(a.company) · \(a.todoReason ?? "")").font(.system(size: 12)).foregroundStyle(Theme.fg2).lineLimit(2)
                        }
                        Spacer(minLength: 4)
                        Button("Open") { show(); model.selectedTodoID = a.id; model.go(.todo) }.buttonStyle(.soft).controlSize(.small)
                    }
                } else {
                    HStack(spacing: 8) { Image(systemName: "checkmark.circle").foregroundStyle(Theme.ok); Text("All clear").font(.system(size: 13)) }
                }
            }
            .padding(12).frame(maxWidth: .infinity, alignment: .leading).background(Theme.card, in: .rect(cornerRadius: 14))
            .animation(Motion.a(.smooth), value: next?.id)

            Button { show(); model.startFocus() } label: {
                HStack(spacing: 8) { Text("Start focus mode"); Kbd(text: "F", onPrimary: true) }.frame(maxWidth: .infinity)
            }
            .buttonStyle(.primary).disabled(model.todos.isEmpty)

            if let run = model.lastRun {
                let c = run.countsValue
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "arrow.clockwise").foregroundStyle(Theme.fg2)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Last run · \(run.started.map { Calendar.current.isDateInToday($0) ? "today \(Fmt.time($0))" : Fmt.dayMonth($0) } ?? "")").font(.system(size: 12.5, weight: .semibold))
                        if run.status == "failed" { Text(run.error ?? "Failed").font(.system(size: 12)).foregroundStyle(Theme.err) }
                        else {
                            HStack(spacing: 4) {
                                Text("\(c.submitted) submitted").foregroundStyle(Theme.ok); Text("·")
                                Text("\(c.queued) queued").foregroundStyle(Theme.warn)
                                if c.errors > 0 { Text("·"); Text("\(c.errors) error").foregroundStyle(Theme.err) }
                                Text("· \(Fmt.duration(run.duration))").foregroundStyle(Theme.fg2)
                            }.font(.system(size: 12))
                        }
                    }
                }
            }
            let interviews = model.recentReplies.filter { $0.category == "interview" && !$0.seen }
            if let r = interviews.first {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "envelope").foregroundStyle(Theme.intv)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(interviews.count == 1 ? "1 interview reply" : "\(interviews.count) interview replies").font(.system(size: 12.5, weight: .semibold))
                        Text([r.company, model.app(r.applicationId)?.interviewDate.map { Fmt.interview($0) }].compactMap { $0 }.joined(separator: " · ")).font(.system(size: 12)).foregroundStyle(Theme.fg2)
                    }
                }
            }
            Divider()
            VStack(spacing: 0) {
                menuRow("Run now…", "⌘R", disabled: !model.online || model.runner.isBusy) { show(); model.showRunSheet = true }
                menuRow("Open Job Pipeline", "⌘O") { show() }
                menuRow("Settings…", "⌘,") { show(); model.go(.settings) }
                menuRow("Quit", "⌘Q") { NSApp.terminate(nil) }
            }
        }
        .padding(14).frame(width: 340)
    }

    private func show() {
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }

    private func menuRow(_ t: String, _ k: String, disabled: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack { Text(t); Spacer(); Text(k).foregroundStyle(Theme.fg2) }.font(.system(size: 13)).padding(.horizontal, 10).padding(.vertical, 6).contentShape(.rect)
        }
        .buttonStyle(MenuRowStyle()).disabled(disabled).opacity(disabled ? 0.45 : 1)
    }
}

struct MenuRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { MenuRowBody(configuration: configuration) }
}

/// Hover state has to live in a View (a ButtonStyle can't hold @State), so the highlight follows the pointer.
private struct MenuRowBody: View {
    let configuration: ButtonStyleConfiguration
    @State private var hover = false
    @Environment(\.isEnabled) private var enabled
    var body: some View {
        configuration.label
            .background(((hover && enabled) || configuration.isPressed) ? Theme.sel.opacity(0.16) : .clear, in: .rect(cornerRadius: 8))
            .onHover { hover = $0 }
            .animation(Motion.a(.easeOut(duration: 0.12)), value: hover)
    }
}
