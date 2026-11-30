import SwiftUI

@main
struct JobPipelineApp: App {
    @State private var model = AppModel()
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        Window("Job Pipeline", id: "main") {
            RootView()
                .environment(model)
                .preferredColorScheme(model.settings.colorScheme)
                .frame(minWidth: 980, minHeight: 640)
                .task { await model.connect() }
                #if DEBUG
                .task { await DebugSnapshot.runIfRequested(model: model) }
                #endif
                .task { await model.schedule.refresh(paths: model.paths) }
        }
        .defaultSize(width: 1280, height: 820)
        .windowToolbarStyle(.unified)
        .commands { AppCommands(model: model) }

        MenuBarExtra {
            MenuBarView().environment(model).preferredColorScheme(model.settings.colorScheme)
        } label: {
            MenuBarLabel().environment(model)
        }
        .menuBarExtraStyle(.window)
    }
}

struct AppCommands: Commands {
    let model: AppModel
    var body: some Commands {
        CommandGroup(after: .sidebar) {
            ForEach(Array(Screen.allCases.enumerated()), id: \.element) { i, s in
                Button(s.title) { model.go(s) }.keyboardShortcut(KeyEquivalent(Character(String((i + 1) % 10))), modifiers: .command)
            }
        }
        CommandMenu("Pipeline") {
            Button("Run now…") { model.showRunSheet = true }.keyboardShortcut("r", modifiers: .command)
                .disabled(!model.online || model.runner.isBusy)
            Button("Start focus mode") { model.startFocus() }.keyboardShortcut("f", modifiers: [.command, .shift])
                .disabled(model.todos.isEmpty)
            Button("Refresh") { Task { await model.nudge() } }.keyboardShortcut("r", modifiers: [.command, .shift])
        }
        CommandGroup(replacing: .appSettings) {
            Button("Settings…") { model.go(.settings) }.keyboardShortcut(",", modifiers: .command)
        }
        #if DEBUG
        CommandMenu("Debug") {
            Toggle("Simulate Offline", isOn: Binding(get: { model.network.simulatedOffline },
                                                     set: { v in animate(.smooth) { model.network.simulatedOffline = v } }))
        }
        #endif
    }
}
