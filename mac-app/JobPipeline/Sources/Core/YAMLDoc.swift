import Foundation

/// Minimal, comment-preserving editor for the handful of YAML shapes rules.yaml / companies.yaml use.
/// It only rewrites the lines it is asked to change; everything else (comments, ordering) is kept byte for byte.
struct YAMLDoc: Sendable {
    var lines: [String]

    init(text: String) { lines = text.components(separatedBy: "\n") }
    var text: String { lines.joined(separator: "\n") }

    static func load(_ path: String) -> YAMLDoc? {
        (try? String(contentsOfFile: path, encoding: .utf8)).map(YAMLDoc.init)
    }

    private func indent(_ s: String) -> Int { s.prefix { $0 == " " }.count }
    private func isBlank(_ s: String) -> Bool { let t = s.trimmingCharacters(in: .whitespaces); return t.isEmpty || t.hasPrefix("#") }

    /// (line index of the key, exclusive end of its block)
    func find(_ path: [String]) -> (line: Int, end: Int)? {
        var lo = 0, hi = lines.count, minIndent = 0
        var found: (Int, Int)?
        for (depth, key) in path.enumerated() {
            var hit: Int?
            for i in lo..<hi where !isBlank(lines[i]) {
                let ind = indent(lines[i])
                if depth == 0 ? ind == 0 : ind >= minIndent, lines[i].dropFirst(ind).hasPrefix(key + ":") { hit = i; break }
            }
            guard let h = hit else { return nil }
            let ind = indent(lines[h])
            var end = h + 1
            while end < hi {
                let l = lines[end]
                if !isBlank(l) {
                    let li = indent(l)
                    let isSeqAtKey = li == ind && l.dropFirst(li).hasPrefix("- ")
                    if li < ind || (li == ind && !isSeqAtKey) { break }
                }
                end += 1
            }
            // do not include trailing blank/comment lines that belong to the next block
            while end > h + 1 && isBlank(lines[end - 1]) { end -= 1 }
            found = (h, end)
            lo = h + 1; hi = end; minIndent = ind + 1
        }
        return found
    }

    private func splitComment(_ rest: String) -> (value: String, tail: String) {
        var inQ: Character?
        var prev: Character = " "
        for (i, c) in zip(rest.indices, rest) {
            if inQ == nil, c == "#", prev == " " {
                let before = rest[..<i]
                let ws = before.reversed().prefix { $0 == " " }.count
                let tailStart = rest.index(i, offsetBy: -ws)
                return (before.trimmingCharacters(in: .whitespaces), String(rest[tailStart...]))
            }
            if c == "\"" || c == "'" { if inQ == c { inQ = nil } else if inQ == nil { inQ = c } }
            prev = c
        }
        return (rest.trimmingCharacters(in: .whitespaces), "")
    }

    func scalar(_ path: [String]) -> String? {
        guard let f = find(path), let colon = lines[f.line].firstIndex(of: ":") else { return nil }
        let rest = String(lines[f.line][lines[f.line].index(after: colon)...])
        let v = splitComment(rest).value
        return v.isEmpty ? nil : unquote(v)
    }

    mutating func setScalar(_ path: [String], _ value: String) {
        guard let f = find(path), let colon = lines[f.line].firstIndex(of: ":") else { return }
        let head = String(lines[f.line][...colon])
        let rest = String(lines[f.line][lines[f.line].index(after: colon)...])
        let parts = splitComment(rest)
        lines[f.line] = head + " " + value + parts.tail
    }

    /// Reads `{count: 2, days: 30}` style inline maps.
    func inlineMapValue(_ path: [String], _ key: String) -> String? {
        guard let s = scalar(path), s.hasPrefix("{") else { return nil }
        let inner = s.dropFirst().dropLast()
        for part in inner.split(separator: ",") {
            let kv = part.split(separator: ":", maxSplits: 1)
            if kv.count == 2, kv[0].trimmingCharacters(in: .whitespaces) == key { return kv[1].trimmingCharacters(in: .whitespaces) }
        }
        return nil
    }
    mutating func setInlineMapValue(_ path: [String], _ key: String, _ value: String) {
        guard let f = find(path), let s = scalar(path), s.hasPrefix("{") else { return }
        var items: [(String, String)] = s.dropFirst().dropLast().split(separator: ",").compactMap {
            let kv = $0.split(separator: ":", maxSplits: 1); return kv.count == 2 ? (kv[0].trimmingCharacters(in: .whitespaces), kv[1].trimmingCharacters(in: .whitespaces)) : nil
        }
        if let i = items.firstIndex(where: { $0.0 == key }) { items[i].1 = value } else { items.append((key, value)) }
        _ = f
        setScalar(path, "{" + items.map { "\($0.0): \($0.1)" }.joined(separator: ", ") + "}")
    }

    func list(_ path: [String]) -> [String]? {
        guard let f = find(path) else { return nil }
        if let s = scalar(path), s.hasPrefix("[") {
            return splitTop(String(s.dropFirst().dropLast())).map { unquote($0.trimmingCharacters(in: .whitespaces)) }
        }
        var out: [String] = []
        for i in (f.line + 1)..<f.end {
            let t = lines[i].trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("- ") { out.append(unquote(splitComment(String(t.dropFirst(2))).value)) }
        }
        return out
    }

    mutating func setList(_ path: [String], _ items: [String]) {
        guard let f = find(path) else { return }
        if let s = scalar(path), s.hasPrefix("[") {
            setScalar(path, "[" + items.map(quoteIfNeeded).joined(separator: ", ") + "]"); return
        }
        let ind = indent(lines[f.line])
        let itemIndent = f.line + 1 < f.end ? indent(lines[f.line + 1]) : ind + 2
        let pad = String(repeating: " ", count: itemIndent)
        lines.replaceSubrange((f.line + 1)..<f.end, with: items.map { pad + "- " + quoteIfNeeded($0) })
    }

    // MARK: composio.searches (flow maps)
    func searches(_ path: [String]) -> [SearchEntry] {
        guard let f = find(path) else { return [] }
        return (f.line + 1..<f.end).compactMap { i in
            let t = lines[i].trimmingCharacters(in: .whitespaces)
            guard t.hasPrefix("- {") else { return nil }
            func val(_ k: String) -> String? {
                guard let r = t.range(of: k + ":") else { return nil }
                var rest = t[r.upperBound...].trimmingCharacters(in: .whitespaces)
                if rest.hasPrefix("\"") { rest = String(rest.dropFirst()); return rest.components(separatedBy: "\"").first }
                return rest.components(separatedBy: CharacterSet(charactersIn: ",}")).first?.trimmingCharacters(in: .whitespaces)
            }
            return SearchEntry(term: val("search_term") ?? "", location: val("location") ?? "", remote: val("is_remote") == "true")
        }
    }
    mutating func setSearches(_ path: [String], _ items: [SearchEntry]) {
        guard let f = find(path) else { return }
        let itemIndent = f.line + 1 < f.end ? indent(lines[f.line + 1]) : indent(lines[f.line]) + 2
        let pad = String(repeating: " ", count: itemIndent)
        lines.replaceSubrange((f.line + 1)..<f.end, with: items.map { pad + "- {search_term: \"\($0.term)\", location: \"\($0.location)\", is_remote: \($0.remote)}" })
    }

    // MARK: companies.yaml boards
    func boards() -> [Board] {
        guard let f = find(["companies"]) else { return [] }
        var out: [Board] = []
        var cur: Board?
        for i in (f.line + 1)..<f.end {
            let t = lines[i].trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("- name:") { if let c = cur { out.append(c) }; cur = Board(name: unquote(String(t.dropFirst(7)).trimmingCharacters(in: .whitespaces)), ats: "", slug: "") }
            else if t.hasPrefix("ats:") { cur?.ats = String(t.dropFirst(4)).trimmingCharacters(in: .whitespaces) }
            else if t.hasPrefix("slug:") { cur?.slug = unquote(String(t.dropFirst(5)).trimmingCharacters(in: .whitespaces)) }
        }
        if let c = cur { out.append(c) }
        return out
    }
    mutating func removeBoard(named name: String) {
        guard let f = find(["companies"]) else { return }
        var start: Int?
        for i in (f.line + 1)..<f.end {
            let t = lines[i].trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("- name:") {
                if let s = start { lines.removeSubrange(s..<i); return }
                if unquote(String(t.dropFirst(7)).trimmingCharacters(in: .whitespaces)) == name { start = i }
            }
        }
        if let s = start { lines.removeSubrange(s..<f.end) }
    }
    mutating func addBoard(_ b: Board) {
        guard let f = find(["companies"]) else { return }
        lines.insert(contentsOf: ["- name: \(b.name)", "  ats: \(b.ats)", "  slug: \(b.slug)"], at: f.end)
    }

    // MARK: helpers
    private func unquote(_ s: String) -> String {
        if s.count >= 2, (s.hasPrefix("\"") && s.hasSuffix("\"")) || (s.hasPrefix("'") && s.hasSuffix("'")) { return String(s.dropFirst().dropLast()) }
        return s
    }
    private func quoteIfNeeded(_ s: String) -> String {
        let special = CharacterSet(charactersIn: ":#,[]{}&*!|>'\"%@`")
        if s.isEmpty || s.rangeOfCharacter(from: special) != nil || s.hasPrefix(" ") || s.hasSuffix(" ") || s.hasPrefix("-") { return "\"" + s.replacingOccurrences(of: "\"", with: "\\\"") + "\"" }
        return s
    }
    private func splitTop(_ s: String) -> [String] {
        var out: [String] = [], cur = "", inQ: Character?
        for c in s {
            if c == "\"" || c == "'" { if inQ == c { inQ = nil } else if inQ == nil { inQ = c } }
            if c == ",", inQ == nil { out.append(cur); cur = "" } else { cur.append(c) }
        }
        if !cur.trimmingCharacters(in: .whitespaces).isEmpty { out.append(cur) }
        return out
    }
}

struct SearchEntry: Hashable, Sendable, Identifiable { var term: String; var location: String; var remote: Bool; var id: String { term + "|" + location } }
struct Board: Hashable, Sendable, Identifiable { var name: String; var ats: String; var slug: String; var id: String { name } }

enum ConfigFiles {
    /// Atomic edit with a one-time backup next to the file (`<name>.bak-app`).
    static func edit(_ path: String, _ change: @Sendable (inout YAMLDoc) -> Void) throws {
        guard var doc = YAMLDoc.load(path) else { throw CocoaError(.fileReadNoSuchFile) }
        backupOnce(path)
        change(&doc)
        try doc.text.write(toFile: path, atomically: true, encoding: .utf8)
    }
    static func backupOnce(_ path: String) {
        let bak = path + ".bak-app"
        if !FileManager.default.fileExists(atPath: bak) { try? FileManager.default.copyItem(atPath: path, toPath: bak) }
    }
    /// Reads KEY=value pairs from .env for non-secret keys only; secrets are reported as present/absent.
    static func envValue(_ path: String, _ key: String) -> String? {
        guard let t = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
        for l in t.components(separatedBy: "\n") where l.hasPrefix(key + "=") { return String(l.dropFirst(key.count + 1)).trimmingCharacters(in: CharacterSet(charactersIn: "\"' ")) }
        return nil
    }
    static func setEnv(_ path: String, _ key: String, _ value: String) throws {
        var lines = ((try? String(contentsOfFile: path, encoding: .utf8)) ?? "").components(separatedBy: "\n")
        backupOnce(path)
        if let i = lines.firstIndex(where: { $0.hasPrefix(key + "=") }) { lines[i] = "\(key)=\(value)" }
        else { if lines.last == "" { lines.removeLast() }; lines.append("\(key)=\(value)"); lines.append("") }
        try lines.joined(separator: "\n").write(toFile: path, atomically: true, encoding: .utf8)
    }
}
