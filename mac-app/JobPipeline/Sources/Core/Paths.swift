import Foundation
import SwiftUI
import ServiceManagement

struct Paths: Sendable, Equatable {
    var root: String
    var dbOverride: String?
    var pipeline: String { root + "/pipeline" }
    var dbPath: String { dbOverride ?? pipeline + "/state/jobs.db" }
    var logsDir: String { pipeline + "/logs" }
    var python: String { pipeline + "/.venv/bin/python" }
    var runNight: String { pipeline + "/run_night.py" }
    var jobsdb: String { pipeline + "/jobsdb.py" }
    var rules: String { pipeline + "/rules.yaml" }
    var companies: String { pipeline + "/companies.yaml" }
    var profile: String { root + "/profile.json" }
    var env: String { pipeline + "/.env" }
    var plistSource: String { pipeline + "/com.marco.jobpipeline.plist" }
    var plistInstalled: String { NSHomeDirectory() + "/Library/LaunchAgents/com.marco.jobpipeline.plist" }
    var masterResume: String { root + "/resume/main.tex" }
    func abs(_ rel: String?) -> String? {
        guard let rel, !rel.isEmpty else { return nil }
        return rel.hasPrefix("/") ? rel : root + "/" + rel
    }
    func appFile(_ app: Application, _ name: String?) -> String? {
        guard let f = abs(app.folder), let name, !name.isEmpty else { return nil }
        return f + "/" + name
    }
    var exists: Bool { FileManager.default.fileExists(atPath: root) }
    /// Default checkout location; override with the JOBPIPELINE_ROOT env var or the Settings screen.
    static let defaultRoot = NSHomeDirectory() + "/job-search"
}

@MainActor @Observable
final class AppSettings {
    var rootPath: String { didSet { UserDefaults.standard.set(rootPath, forKey: "rootPath") } }
    var appearance: String { didSet { UserDefaults.standard.set(appearance, forKey: "appearance") } }
    var morningNotification: Bool { didSet { UserDefaults.standard.set(morningNotification, forKey: "morningNotification") } }
    var launchAtLogin: Bool = false
    let dbOverride: String?

    init() {
        let d = UserDefaults.standard
        let env = ProcessInfo.processInfo.environment
        rootPath = env["JOBPIPELINE_ROOT"] ?? d.string(forKey: "rootPath") ?? Paths.defaultRoot
        appearance = env["JOBPIPELINE_APPEARANCE"] ?? d.string(forKey: "appearance") ?? "system"
        morningNotification = d.object(forKey: "morningNotification") as? Bool ?? true
        dbOverride = env["JOBPIPELINE_DB"] ?? d.string(forKey: "JOBPIPELINE_DB")
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }
    var paths: Paths { Paths(root: rootPath, dbOverride: dbOverride) }
    var colorScheme: ColorScheme? { appearance == "dark" ? .dark : appearance == "light" ? .light : nil }

    func setLaunchAtLogin(_ on: Bool) throws {
        if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }
}
