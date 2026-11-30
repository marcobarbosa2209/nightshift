#if DEBUG
import SwiftUI
import AppKit

/// Development aid: when JOBPIPELINE_SNAPSHOT_DIR is set, walks through the screens and writes PNGs of the window
/// (screencapture needs a permission this tool doesn't have, so the app photographs itself).
@MainActor
enum DebugSnapshot {
    static func runIfRequested(model: AppModel) async {
        guard let dir = ProcessInfo.processInfo.environment["JOBPIPELINE_SNAPSHOT_DIR"] else { return }
        let steps = (ProcessInfo.processInfo.environment["JOBPIPELINE_SNAPSHOT_STEPS"] ?? "today,todo,focus,applications,inspector,runs,runsheet,discovery,replies,emails,companies,stats,settings,menubar").split(separator: ",").map(String.init)
        let tag = ProcessInfo.processInfo.environment["JOBPIPELINE_SNAPSHOT_TAG"] ?? "light"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try? await Task.sleep(for: .seconds(2.5))
        for step in steps {
            switch step {
            case "focus": model.go(.todo); try? await Task.sleep(for: .seconds(0.6)); model.startFocus()
            case "inspector": model.endFocus(); model.selectedAppID = "A0087"; model.go(.applications)
            case "runsheet": model.go(.runs); try? await Task.sleep(for: .seconds(0.6)); model.showRunSheet = true
            case "menubar": break
            case "todo-q": model.endFocus(); model.selectedTodoID = "A0111"; model.go(.todo)
            case "todo-email": model.endFocus(); model.selectedTodoID = "A0106"; model.go(.todo)
            default:
                model.endFocus()
                if let s = Screen(rawValue: step) { model.go(s) }
            }
            try? await Task.sleep(for: .seconds(2.2))
            if step == "menubar" {
                let r = ImageRenderer(content: MenuBarView().environment(model).frame(width: 340).background(Theme.win).environment(\.colorScheme, tag == "dark" ? .dark : .light))
                r.scale = 2
                if let img = r.nsImage { save(img, "\(dir)/\(step)-\(tag).png") }
                continue
            }
            if step == "runsheet", let w = mainWindow(), let sheet = w.sheets.first { snapshot(sheet, "\(dir)/\(step)-\(tag).png"); model.showRunSheet = false; try? await Task.sleep(for: .seconds(0.6)); continue }
            if let w = mainWindow() { snapshot(w, "\(dir)/\(step)-\(tag).png") }
        }
        if ProcessInfo.processInfo.environment["JOBPIPELINE_SNAPSHOT_QUIT"] != nil { NSApp.terminate(nil) }
    }

    static func mainWindow() -> NSWindow? {
        NSApp.windows.filter { $0.isVisible && !($0 is NSPanel) }.max { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
    }

    static func snapshot(_ w: NSWindow, _ path: String) {
        guard let v = w.contentView?.superview ?? w.contentView else { return }
        guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: rep)
        if let data = rep.representation(using: .png, properties: [:]) { try? data.write(to: URL(fileURLWithPath: path)) }
    }
    static func save(_ img: NSImage, _ path: String) {
        guard let t = img.tiffRepresentation, let rep = NSBitmapImageRep(data: t), let png = rep.representation(using: .png, properties: [:]) else { return }
        try? png.write(to: URL(fileURLWithPath: path))
    }
}
#endif
