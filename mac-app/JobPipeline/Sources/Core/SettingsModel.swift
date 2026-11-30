import Foundation
import SwiftUI

struct SavedAnswer: Identifiable, Hashable, Sendable { var id = UUID(); var match: String; var answer: String }

struct OllamaTags: Decodable, Sendable { struct M: Decodable, Sendable { let name: String }; let models: [M] }

@MainActor @Observable
final class SettingsModel {
    var loaded = false
    var error: String?
    // searches
    var searches: [SearchEntry] = []
    var hoursOld = 72
    var sites: [String] = []
    var maxCalls = 3
    var boards: [Board] = []
    // rules
    var limitCount = 2
    var limitDays = 30
    var perRun = 1
    var emailMax = 5
    var titleExclude: [String] = []
    var locationOk: [String] = []
    // models
    var installed: [String] = []
    var ollamaReachable: Bool?
    var screenModel = ""
    var writeModel = ""
    var testing = false
    var testResult: String?
    // profile
    var answers: [SavedAnswer] = []
    var skills: [String] = []
    // integrations
    var composioKeySet = false
    var ollamaAtLogin = false

    private var paths: Paths = Paths(root: Paths.defaultRoot)
    weak var model: AppModel?

    func load(_ paths: Paths) async {
        self.paths = paths
        let snap = await Task.detached { SettingsModel.readAll(paths) }.value
        searches = snap.searches; hoursOld = snap.hoursOld; sites = snap.sites; maxCalls = snap.maxCalls; boards = snap.boards
        limitCount = snap.limitCount; limitDays = snap.limitDays; perRun = snap.perRun; emailMax = snap.emailMax; titleExclude = snap.titleExclude; locationOk = snap.locationOk
        screenModel = snap.screenModel; writeModel = snap.writeModel; answers = snap.answers; skills = snap.skills; composioKeySet = snap.keySet
        loaded = true
        await refreshOllama()
        ollamaAtLogin = (await Shell.run("/bin/launchctl", ["list", "com.marco.ollama"])).ok
    }

    struct Snapshot: Sendable {
        var searches: [SearchEntry] = []; var hoursOld = 72; var sites: [String] = []; var maxCalls = 3; var boards: [Board] = []
        var limitCount = 2, limitDays = 30, perRun = 1, emailMax = 5; var titleExclude: [String] = [], locationOk: [String] = []
        var screenModel = "", writeModel = ""; var answers: [SavedAnswer] = []; var skills: [String] = []; var keySet = false
    }

    nonisolated static func readAll(_ p: Paths) -> Snapshot {
        var s = Snapshot()
        if let r = YAMLDoc.load(p.rules) {
            s.searches = r.searches(["composio", "searches"])
            s.hoursOld = Int(r.scalar(["composio", "hours_old"]) ?? "") ?? 72
            s.sites = r.list(["composio", "site_name"]) ?? []
            s.maxCalls = Int(r.scalar(["composio", "max_calls_per_night"]) ?? "") ?? 3
            s.limitCount = Int(r.inlineMapValue(["company_limit"], "count") ?? "") ?? 2
            s.limitDays = Int(r.inlineMapValue(["company_limit"], "days") ?? "") ?? 30
            s.perRun = Int(r.scalar(["max_applications_per_company_per_run"]) ?? "") ?? 1
            s.emailMax = Int(r.scalar(["email", "max_per_night"]) ?? "") ?? 5
            s.titleExclude = r.list(["title_exclude"]) ?? []
            s.locationOk = r.list(["location_ok"]) ?? []
        }
        if let c = YAMLDoc.load(p.companies) { s.boards = c.boards() }
        s.screenModel = ConfigFiles.envValue(p.env, "SCREEN_MODEL") ?? ""
        s.writeModel = ConfigFiles.envValue(p.env, "WRITE_MODEL") ?? ""
        s.keySet = !(ConfigFiles.envValue(p.env, "COMPOSIO_API_KEY") ?? "").isEmpty
        if let d = FileManager.default.contents(atPath: p.profile), let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
            s.answers = (o["savedAnswers"] as? [[String: Any]] ?? []).map { SavedAnswer(match: $0["match"] as? String ?? "", answer: $0["answer"] as? String ?? "") }
            s.skills = splitSkills(o["skills"] as? String ?? "")
        }
        return s
    }

    nonisolated static func splitSkills(_ s: String) -> [String] {
        var out: [String] = [], cur = "", depth = 0
        for c in s { if c == "(" { depth += 1 } else if c == ")" { depth -= 1 }
            if c == ",", depth == 0 { out.append(cur.trimmingCharacters(in: .whitespaces)); cur = "" } else { cur.append(c) } }
        if !cur.trimmingCharacters(in: .whitespaces).isEmpty { out.append(cur.trimmingCharacters(in: .whitespaces)) }
        return out
    }

    // MARK: Rules editing

    func editRules(_ change: @escaping @Sendable (inout YAMLDoc) -> Void) {
        let path = paths.rules
        Task {
            do { try await Task.detached { try ConfigFiles.edit(path, change) }.value }
            catch { fail("Couldn't save rules.yaml. \(error.localizedDescription)"); await load(paths) }
        }
    }
    func editCompanies(_ change: @escaping @Sendable (inout YAMLDoc) -> Void) {
        let path = paths.companies
        Task {
            do { try await Task.detached { try ConfigFiles.edit(path, change) }.value }
            catch { fail("Couldn't save companies.yaml. \(error.localizedDescription)"); await load(paths) }
        }
    }
    private func fail(_ m: String) { error = m; model?.toast(m, kind: .error) }

    func setSearches(_ v: [SearchEntry]) { animate { searches = v }; editRules { $0.setSearches(["composio", "searches"], v) } }
    func setHours(_ v: Int) { hoursOld = v; editRules { $0.setScalar(["composio", "hours_old"], "\(v)") } }
    func setMaxCalls(_ v: Int) { maxCalls = max(0, v); let n = maxCalls; editRules { $0.setScalar(["composio", "max_calls_per_night"], "\(n)") } }
    func setEmailMax(_ v: Int) { emailMax = max(0, v); let n = emailMax; editRules { $0.setScalar(["email", "max_per_night"], "\(n)") } }
    func setLimit(count: Int? = nil, days: Int? = nil) {
        if let count { limitCount = max(1, count); let n = limitCount; editRules { $0.setInlineMapValue(["company_limit"], "count", "\(n)") } }
        if let days { limitDays = max(1, days); let n = limitDays; editRules { $0.setInlineMapValue(["company_limit"], "days", "\(n)") } }
    }
    func setTitleExclude(_ v: [String]) { animate { titleExclude = v }; editRules { $0.setList(["title_exclude"], v) } }
    func setLocationOk(_ v: [String]) { animate { locationOk = v }; editRules { $0.setList(["location_ok"], v) } }
    func toggleSite(_ s: String, _ on: Bool) {
        var v = sites; if on { if !v.contains(s) { v.append(s) } } else { v.removeAll { $0 == s } }
        sites = v; let final = v; editRules { $0.setList(["composio", "site_name"], final) }
    }
    func removeBoard(_ b: Board) { animate { boards.removeAll { $0 == b } }; editCompanies { $0.removeBoard(named: b.name) } }
    func addBoard(_ b: Board) { animate { boards.append(b) }; editCompanies { $0.addBoard(b) } }

    // MARK: Profile

    func saveProfile() {
        let path = paths.profile
        let answers = self.answers, skills = self.skills
        Task {
            do {
                try await Task.detached {
                    guard let d = FileManager.default.contents(atPath: path), var o = try JSONSerialization.jsonObject(with: d) as? [String: Any] else { throw CocoaError(.fileReadCorruptFile) }
                    ConfigFiles.backupOnce(path)
                    o["savedAnswers"] = answers.filter { !$0.match.isEmpty }.map { ["match": $0.match, "answer": $0.answer] }
                    o["skills"] = skills.joined(separator: ", ")
                    let out = try JSONSerialization.data(withJSONObject: o, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
                    try out.write(to: URL(fileURLWithPath: path), options: .atomic)
                }.value
            } catch { fail("Couldn't save profile.json. \(error.localizedDescription)") }
        }
    }

    // MARK: Models / Ollama

    func refreshOllama() async {
        guard let url = URL(string: "http://127.0.0.1:11434/api/tags") else { return }
        var req = URLRequest(url: url); req.timeoutInterval = 3
        do {
            let (data, _) = try await URLSession.shared.data(for: req)
            let tags = try JSONDecoder().decode(OllamaTags.self, from: data)
            installed = tags.models.map(\.name).sorted(); ollamaReachable = true
        } catch { ollamaReachable = false }
    }

    func setModel(screen: String? = nil, write: String? = nil) {
        let path = paths.env
        if let screen { screenModel = screen }
        if let write { writeModel = write }
        Task {
            do {
                try await Task.detached {
                    if let screen { try ConfigFiles.setEnv(path, "SCREEN_MODEL", screen) }
                    if let write { try ConfigFiles.setEnv(path, "WRITE_MODEL", write) }
                }.value
            } catch { fail("Couldn't save the model choice. \(error.localizedDescription)") }
        }
    }

    func testModels() async {
        testing = true; testResult = nil
        defer { testing = false }
        var parts: [String] = []
        for m in Set([screenModel, writeModel]).filter({ !$0.isEmpty }).sorted() {
            let t0 = Date()
            do {
                var req = URLRequest(url: URL(string: "http://127.0.0.1:11434/api/generate")!)
                req.httpMethod = "POST"; req.timeoutInterval = 90
                req.httpBody = try JSONSerialization.data(withJSONObject: ["model": m, "prompt": "Reply with the single word OK.", "stream": false, "options": ["num_predict": 8]])
                let (_, resp) = try await URLSession.shared.data(for: req)
                let ok = (resp as? HTTPURLResponse)?.statusCode == 200
                parts.append("\(m): \(ok ? "OK" : "failed") in \(String(format: "%.1f", Date().timeIntervalSince(t0))) s")
            } catch { parts.append("\(m): \(error.localizedDescription)") }
        }
        withAnimation { testResult = parts.isEmpty ? "Pick a model first." : parts.joined(separator: " · ") }
    }

    func setOllamaAtLogin(_ on: Bool) async {
        let dest = NSHomeDirectory() + "/Library/LaunchAgents/com.marco.ollama.plist"
        if on {
            if !FileManager.default.fileExists(atPath: dest) { try? FileManager.default.copyItem(atPath: paths.pipeline + "/com.marco.ollama.plist", toPath: dest) }
            _ = await Shell.run("/bin/launchctl", ["load", "-w", dest])
        } else { _ = await Shell.run("/bin/launchctl", ["unload", "-w", dest]) }
        ollamaAtLogin = (await Shell.run("/bin/launchctl", ["list", "com.marco.ollama"])).ok
    }

    func replaceKey(_ key: String) async -> Bool {
        let path = paths.env
        do { try await Task.detached { try ConfigFiles.setEnv(path, "COMPOSIO_API_KEY", key) }.value; composioKeySet = true; return true }
        catch { fail("Couldn't save the key. \(error.localizedDescription)"); return false }
    }
}
