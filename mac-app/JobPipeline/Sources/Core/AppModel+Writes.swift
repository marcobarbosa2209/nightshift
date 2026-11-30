import Foundation
import SwiftUI
import GRDB

extension AppModel {
    // MARK: Status changes (to-do actions)

    func markSubmitted(_ ids: [String], note: String? = nil) {
        changeStatus(ids, to: "submitted", kind: "submitted", title: "Marked submitted", detail: note, nextStep: "Wait for a reply", toastText: ids.count == 1 ? "Marked submitted" : "\(ids.count) marked submitted")
    }
    func markSkipped(_ ids: [String], reason: String? = nil) {
        changeStatus(ids, to: "skipped", kind: "skipped", title: "Marked skipped", detail: reason, nextStep: nil, toastText: ids.count == 1 ? "Marked skipped" : "\(ids.count) marked skipped")
    }
    func setStatus(_ id: String, to status: String) {
        guard let a = app(id), a.status != status else { return }
        let label = StatusKind(rawValue: status)?.label ?? status
        changeStatus([id], to: status, kind: "status_change", title: "Status · \(label)", detail: nil, nextStep: nil, toastText: nil, keepTodo: status == "needs_you")
    }

    private func changeStatus(_ ids: [String], to status: String, kind: String, title: String, detail: String?, nextStep: String?,
                              toastText: String?, keepTodo: Bool = false) {
        let old = apps
        let olds = old.filter { ids.contains($0.id) }
        guard !olds.isEmpty else { return }
        advanceSelection(removing: ids)
        let nowS = Fmt.iso()
        let idSet = Set(ids)
        let det = detail?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        commit("update the status", apply: { [self] in
            for i in apps.indices where idSet.contains(apps[i].id) {
                apps[i].status = status
                if !keepTodo { apps[i].todoKind = nil; apps[i].todoReason = nil }
                apps[i].snoozedUntil = nil
                apps[i].statusUpdatedAt = nowS; apps[i].updatedAt = nowS
                if let nextStep, (apps[i].nextStep ?? "").isEmpty || status == "submitted" { apps[i].nextStep = nextStep }
                if status == "skipped" { apps[i].nextStep = nil }
            }
        }, rollback: { [weak self] in self?.apps = old }) { db in
            for id in ids {
                try db.execute(sql: """
                    UPDATE applications SET status = ?, todo_kind = CASE WHEN ? THEN todo_kind ELSE NULL END,
                      todo_reason = CASE WHEN ? THEN todo_reason ELSE NULL END, snoozed_until = NULL,
                      next_step = CASE WHEN ? IS NOT NULL THEN ? WHEN ? = 'skipped' THEN NULL ELSE next_step END,
                      status_updated_at = ?, updated_at = ? WHERE id = ?
                    """, arguments: [status, keepTodo, keepTodo, nextStep, nextStep, status, nowS, nowS, id])
                try db.execute(sql: "INSERT INTO events(at, application_id, kind, title, detail, actor) VALUES (?,?,?,?,?, 'user')",
                               arguments: [nowS, id, kind, title, det])
            }
        }
        if let toastText {
            toast(toastText, actionTitle: "Undo") { [weak self] in self?.restore(olds) }
        }
    }

    /// Puts earlier versions of applications back (undo).
    func restore(_ olds: [Application]) {
        let old = apps
        let nowS = Fmt.iso()
        let map = Dictionary(uniqueKeysWithValues: olds.map { ($0.id, $0) })
        commit("undo", apply: { [self] in
            for i in apps.indices { if let o = map[apps[i].id] { apps[i] = o } }
            // Put the cursor back on what was just restored, so Undo lands where the user was.
            if let first = olds.first(where: \.isTodo) { selectedTodoID = first.id }
        }, rollback: { [weak self] in self?.apps = old }) { db in
            for o in olds {
                try db.execute(sql: "UPDATE applications SET status=?, todo_kind=?, todo_reason=?, next_step=?, snoozed_until=?, status_updated_at=?, updated_at=? WHERE id=?",
                               arguments: [o.status, o.todoKind, o.todoReason, o.nextStep, o.snoozedUntil, o.statusUpdatedAt, nowS, o.id])
                try db.execute(sql: "INSERT INTO events(at, application_id, kind, title, actor) VALUES (?,?,?,?, 'user')", arguments: [nowS, o.id, "status_change", "Undone"])
            }
        }
    }

    func snooze(_ ids: [String], until: Date, label: String = "Snoozed") {
        let old = apps
        advanceSelection(removing: ids)
        let untilS = Fmt.iso(until), nowS = Fmt.iso()
        let idSet = Set(ids)
        commit("snooze", apply: { [self] in
            for i in apps.indices where idSet.contains(apps[i].id) { apps[i].snoozedUntil = untilS; apps[i].updatedAt = nowS }
        }, rollback: { [weak self] in self?.apps = old }) { db in
            for id in ids {
                try db.execute(sql: "UPDATE applications SET snoozed_until = ?, updated_at = ? WHERE id = ?", arguments: [untilS, nowS, id])
                try db.execute(sql: "INSERT INTO events(at, application_id, kind, title, detail, actor) VALUES (?,?,?,?,?, 'user')",
                               arguments: [nowS, id, "note", "Snoozed", "Until \(untilS)"])
            }
        }
        toast(ids.count == 1 ? "Snoozed" : "\(ids.count) snoozed", actionTitle: "Undo") { [weak self] in self?.unsnooze(ids) }
    }
    func snoozeTomorrow(_ ids: [String]) {
        let cal = Calendar.current
        let d = cal.date(bySettingHour: 8, minute: 0, second: 0, of: cal.date(byAdding: .day, value: 1, to: .now) ?? .now) ?? .now
        snooze(ids, until: d)
    }
    func unsnooze(_ ids: [String]) {
        let old = apps
        let idSet = Set(ids)
        commit("undo the snooze", apply: { [self] in
            for i in apps.indices where idSet.contains(apps[i].id) { apps[i].snoozedUntil = nil }
        }, rollback: { [weak self] in self?.apps = old }) { db in
            for id in ids { try db.execute(sql: "UPDATE applications SET snoozed_until = NULL WHERE id = ?", arguments: [id]) }
        }
    }

    private func advanceSelection(removing ids: [String]) {
        guard let sel = selectedTodoID, ids.contains(sel), let i = todos.firstIndex(where: { $0.id == sel }) else { return }
        let rest = todos.filter { !ids.contains($0.id) }
        let after = todos.dropFirst(i + 1).first { !ids.contains($0.id) }
        selectedTodoID = (after ?? rest.last)?.id
    }

    // MARK: Fields

    func setNextStep(_ id: String, _ text: String) { setField(id, column: "next_step", label: "save the next step", value: text.nilIfEmpty, \.nextStep) }
    /// Saves a note. With `undoTo`, shows one "Note saved" toast per application whose Undo puts that text back.
    func setNotes(_ id: String, _ text: String, undoTo original: String? = nil) {
        setField(id, column: "notes", label: "save the note", value: text.nilIfEmpty, \.notes)
        guard let original, original != text else { return }
        toast("Note saved", key: "note-\(id)", actionTitle: "Undo") { [weak self] in
            self?.setField(id, column: "notes", label: "undo the note", value: original.nilIfEmpty, \.notes)
        }
    }
    func setInterview(_ id: String, _ date: Date?) {
        let v = date.map { Fmt.iso($0) }
        setField(id, column: "interview_at", label: "save the interview date", value: v, \.interviewAt)
        if let v {
            let nowS = Fmt.iso()
            Task { [pool] in try? await pool?.write { db in try db.execute(sql: "INSERT INTO events(at, application_id, kind, title, detail, actor) VALUES (?,?,?,?,?, 'user')", arguments: [nowS, id, "interview", "Interview set", v]) } }
        }
    }

    private func setField(_ id: String, column: String, label: String, value: String?, _ key: WritableKeyPath<Application, String?>) {
        let old = apps
        let nowS = Fmt.iso()
        commit(label, apply: { [self] in
            if let i = apps.firstIndex(where: { $0.id == id }) { apps[i][keyPath: key] = value; apps[i].updatedAt = nowS }
        }, rollback: { [weak self] in self?.apps = old }) { db in
            try db.execute(sql: "UPDATE applications SET \(column) = ?, updated_at = ? WHERE id = ?", arguments: [value, nowS, id])
        }
    }

    // MARK: Questions

    func answer(_ q: Question, text: String, saveAsStandard: Bool) {
        guard let qid = q.id else { return }
        let old = questions
        let nowS = Fmt.iso()
        let aid = q.applicationId
        commit("save the answer", apply: { [self] in
            var list = questions[aid] ?? []
            if let i = list.firstIndex(where: { $0.id == qid }) { list[i].answer = text; list[i].answeredAt = nowS; list[i].saveAsStandard = saveAsStandard }
            questions[aid] = list
        }, rollback: { [weak self] in self?.questions = old }) { db in
            try db.execute(sql: "UPDATE questions SET answer = ?, answered_at = ?, save_as_standard = ? WHERE id = ?", arguments: [text, nowS, saveAsStandard, qid])
            try db.execute(sql: "INSERT INTO events(at, application_id, kind, title, detail, actor) VALUES (?,?,?,?,?, 'user')",
                           arguments: [nowS, aid, "answer_saved", saveAsStandard ? "Answer saved as standard" : "Answered a question", q.label])
            try db.execute(sql: "UPDATE applications SET updated_at = ? WHERE id = ?", arguments: [nowS, aid])
        }
    }

    // MARK: Replies

    func markReplySeen(_ gmailId: String, seen: Bool = true) {
        let old = recentReplies
        commit("update the reply", apply: { [self] in
            if let i = recentReplies.firstIndex(where: { $0.gmailId == gmailId }) { recentReplies[i].seen = seen }
        }, rollback: { [weak self] in self?.recentReplies = old }, affectsExport: false) { db in
            try db.execute(sql: "UPDATE replies SET seen = ? WHERE gmail_id = ?", arguments: [seen, gmailId])
        }
    }

    // MARK: kv (app.* keys only)

    func writeKV(_ key: String, json: String) {
        precondition(key.hasPrefix("app."))
        let nowS = Fmt.iso()
        let old = kv
        commit("save a setting", apply: { [self] in kv[key] = json }, rollback: { [weak self] in self?.kv = old }, affectsExport: false) { db in
            try db.execute(sql: "INSERT INTO kv(key, value, updated_at) VALUES (?,?,?) ON CONFLICT(key) DO UPDATE SET value = excluded.value, updated_at = excluded.updated_at", arguments: [key, json, nowS])
        }
    }
}

extension String {
    var nilIfEmpty: String? { let t = trimmingCharacters(in: .whitespacesAndNewlines); return t.isEmpty ? nil : self }
}
