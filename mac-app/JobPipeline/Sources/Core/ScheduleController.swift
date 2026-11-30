import Foundation
import SwiftUI

@MainActor @Observable
final class ScheduleController {
    static let label = "com.marco.jobpipeline"
    var loaded = false
    var enabled = false
    var hour = 1
    var minute = 0
    var live = true
    var installed = false
    var busy = false
    var error: String?

    var timeText: String { String(format: "%02d:%02d", hour, minute) }

    func nextRun(now: Date = .now) -> Date {
        let cal = Calendar.current
        let today = cal.date(bySettingHour: hour, minute: minute, second: 0, of: now) ?? now
        return today > now ? today : (cal.date(byAdding: .day, value: 1, to: today) ?? today)
    }
    func nextRunText(now: Date = .now) -> String {
        let d = nextRun(now: now)
        return Calendar.current.isDateInToday(d) ? "tonight at \(timeText)".replacingOccurrences(of: "tonight", with: hour < 5 || hour >= 18 ? "tonight" : "today") : "tomorrow at \(timeText)"
    }
    func countdown(now: Date = .now) -> String {
        let m = Int(nextRun(now: now).timeIntervalSince(now) / 60)
        return m >= 60 ? "In \(m / 60) h \(m % 60) min" : "In \(m) min"
    }

    func refresh(paths: Paths) async {
        let plistPath = paths.plistInstalled
        installed = FileManager.default.fileExists(atPath: plistPath)
        let src = installed ? plistPath : paths.plistSource
        if let data = FileManager.default.contents(atPath: src),
           let obj = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
            if let cal = obj["StartCalendarInterval"] as? [String: Int] { hour = cal["Hour"] ?? hour; minute = cal["Minute"] ?? minute }
            if let args = obj["ProgramArguments"] as? [String] { live = args.contains("--live") }
        }
        let r = await Shell.run("/bin/launchctl", ["list", Self.label])
        enabled = r.ok
        loaded = true
    }

    func setEnabled(_ on: Bool, paths: Paths) async {
        busy = true; error = nil
        defer { busy = false }
        let fm = FileManager.default
        if on {
            if !fm.fileExists(atPath: paths.plistInstalled) {
                do {
                    try fm.createDirectory(atPath: (paths.plistInstalled as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
                    try fm.copyItem(atPath: paths.plistSource, toPath: paths.plistInstalled)
                } catch { self.error = "Couldn't install the schedule: \(error.localizedDescription)"; return }
            }
            let r = await Shell.run("/bin/launchctl", ["load", "-w", paths.plistInstalled])
            if !r.ok && !r.err.contains("already") { error = "launchctl: \(r.err.isEmpty ? r.out : r.err)" }
        } else {
            let r = await Shell.run("/bin/launchctl", ["unload", "-w", paths.plistInstalled])
            if !r.ok && !r.err.contains("Could not find") { error = "launchctl: \(r.err.isEmpty ? r.out : r.err)" }
        }
        await refresh(paths: paths)
    }

    func update(hour: Int? = nil, minute: Int? = nil, live: Bool? = nil, paths: Paths) async {
        busy = true; error = nil
        defer { busy = false }
        let fm = FileManager.default
        if !fm.fileExists(atPath: paths.plistInstalled) {
            try? fm.createDirectory(atPath: (paths.plistInstalled as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try? fm.copyItem(atPath: paths.plistSource, toPath: paths.plistInstalled)
        }
        guard let data = fm.contents(atPath: paths.plistInstalled),
              var obj = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            error = "Couldn't read the schedule file."; return
        }
        if hour != nil || minute != nil { obj["StartCalendarInterval"] = ["Hour": hour ?? self.hour, "Minute": minute ?? self.minute] }
        if let live, var args = obj["ProgramArguments"] as? [String] {
            args.removeAll { $0 == "--live" || $0 == "--dry-run" }
            args.append(live ? "--live" : "--dry-run")
            obj["ProgramArguments"] = args
        }
        do {
            let out = try PropertyListSerialization.data(fromPropertyList: obj, format: .xml, options: 0)
            try out.write(to: URL(fileURLWithPath: paths.plistInstalled), options: .atomic)
        } catch { self.error = "Couldn't save the schedule: \(error.localizedDescription)"; return }
        if enabled {
            _ = await Shell.run("/bin/launchctl", ["unload", paths.plistInstalled])
            let r = await Shell.run("/bin/launchctl", ["load", "-w", paths.plistInstalled])
            if !r.ok { error = "launchctl: \(r.err)" }
        }
        await refresh(paths: paths)
    }
}
