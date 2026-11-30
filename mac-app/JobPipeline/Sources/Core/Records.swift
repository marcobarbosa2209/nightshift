import Foundation
import GRDB

// MARK: - Applications

struct Application: Codable, FetchableRecord, PersistableRecord, Identifiable, Hashable, Sendable {
    static let databaseTableName = "applications"
    static let databaseColumnDecodingStrategy = DatabaseColumnDecodingStrategy.convertFromSnakeCase
    static let databaseColumnEncodingStrategy = DatabaseColumnEncodingStrategy.convertToSnakeCase

    var id: String
    var createdAt: String
    var updatedAt: String
    var statusUpdatedAt: String
    var company: String
    var role: String
    var type: String
    var term: String?
    var location: String?
    var city: String?
    var workMode: String?
    var source: String?
    var board: String?
    var status: String
    var todoKind: String?
    var todoReason: String?
    var snoozedUntil: String?
    var nextStep: String?
    var interviewAt: String?
    var deadline: String?
    var postingUrl: String?
    var applyUrl: String?
    var folder: String?
    var resumeFile: String?
    var letterFile: String?
    var gaps: String?
    var notes: String?
    var screenDecision: String?
    var screenReason: String?
    var runId: String?
    var description: String?

    /// Every column except the (large) posting text. Used by list observations.
    static let listColumns: [Column] = [
        "id", "created_at", "updated_at", "status_updated_at", "company", "role", "type", "term", "location", "city",
        "work_mode", "source", "board", "status", "todo_kind", "todo_reason", "snoozed_until", "next_step",
        "interview_at", "deadline", "posting_url", "apply_url", "folder", "resume_file", "letter_file", "gaps",
        "notes", "screen_decision", "screen_reason", "run_id",
    ].map { Column($0) }
}

extension Application {
    var statusKind: StatusKind { StatusKind(rawValue: status) ?? .needsYou }
    var todo: TodoKind { TodoKind(rawValue: todoKind ?? "") ?? (status == "ready" ? .ready : .humanCheck) }
    var isTodo: Bool { status == "needs_you" || status == "ready" }
    var statusDate: Date? { Fmt.date(statusUpdatedAt) }
    var createdDate: Date? { Fmt.date(createdAt) }
    var deadlineDate: Date? { deadline.flatMap { Fmt.day($0) } }
    var interviewDate: Date? { interviewAt.flatMap { Fmt.date($0) } }
    var modeLabel: String {
        switch workMode { case "onsite": "On-site"; case "hybrid": "Hybrid"; case "remote": "Remote"; default: "" }
    }
    var typeLabel: String {
        switch type { case "internship": "Internship"; case "iefp_internship": "IEFP internship"; case "spontaneous": "Spontaneous"; default: "Job" }
    }
    var placeLine: String { [city ?? location, modeLabel].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ") }
    var sourceLabel: String { board ?? source?.capitalized ?? "" }

    static func placeholder(_ i: Int) -> Application {
        Application(id: "P\(i)", createdAt: "", updatedAt: "", statusUpdatedAt: "", company: "Company name", role: "Software Engineer placeholder",
                    type: "job", city: "Porto", workMode: "hybrid", source: "ats", board: "Greenhouse", status: "needs_you",
                    todoKind: "human_check", todoReason: "reCAPTCHA on the last page")
    }
}

enum StatusKind: String, CaseIterable, Sendable {
    case needsYou = "needs_you", ready, submitted, error, skipped, interview, assessment, rejected, offer, withdrawn
    var label: String {
        switch self {
        case .needsYou: "Needs you"; case .ready: "Ready to submit"; case .submitted: "Submitted"; case .error: "Error"
        case .skipped: "Skipped"; case .interview: "Interview"; case .assessment: "Coding test"; case .rejected: "Rejected"
        case .offer: "Offer"; case .withdrawn: "Withdrawn"
        }
    }
}

enum TodoKind: String, CaseIterable, Sendable {
    case humanCheck = "human_check", signIn = "sign_in", question, emailApprove = "email_approve"
    case applyByHand = "apply_by_hand", checkWentThrough = "check_went_through", ready
    var groupTitle: String {
        switch self {
        case .humanCheck: "Human checks"; case .signIn: "Sign-ins"; case .question: "Questions"; case .emailApprove: "Emails to approve"
        case .applyByHand: "Apply by hand"; case .checkWentThrough: "Check it went through"; case .ready: "Ready to submit"
        }
    }
    var tileTitle: String {
        switch self {
        case .humanCheck: "Human checks"; case .signIn: "Sign-ins"; case .question: "Questions to answer"; case .emailApprove: "Emails to approve"
        case .applyByHand: "Apply by hand"; case .checkWentThrough: "Check it went through"; case .ready: "Ready to submit"
        }
    }
    var explanation: String {
        switch self {
        case .humanCheck: "The form is filled in. Open it, solve the check and press Submit."
        case .signIn: "Their site needs an account. Sign in or create one, then the extension fills the rest."
        case .question: "Answer it once here. It goes into the pre-fill plan, and you can keep it for next time."
        case .emailApprove: "Drafted for you. Nothing is sent until you approve it."
        case .applyByHand: "The pipeline could not fill this one. Apply by hand with the tailored resume."
        case .checkWentThrough: "Submit was clicked but no confirmation page appeared. Check your inbox or the site, then mark it."
        case .ready: "Everything is filled in and checked. Review it and press Submit."
        }
    }
    var openLabel: String { self == .applyByHand ? "Open application" : "Open application" }
    var order: Int { Self.allCases.firstIndex(of: self) ?? 0 }
}

// MARK: - Other tables

struct Run: Codable, FetchableRecord, PersistableRecord, Identifiable, Hashable, Sendable {
    static let databaseTableName = "runs"
    static let databaseColumnDecodingStrategy = DatabaseColumnDecodingStrategy.convertFromSnakeCase
    static let databaseColumnEncodingStrategy = DatabaseColumnEncodingStrategy.convertToSnakeCase
    var id: String
    var startedAt: String
    var endedAt: String?
    var mode: String
    var trigger: String
    var sources: String
    var limitN: Int?
    var discoverMin: Int?
    var onlyUrl: String?
    var status: String
    var pid: Int?
    var progress: String?
    var counts: String?
    var sourcesDetail: String?
    var composioCalls: Int?
    var error: String?
    var logPath: String?
    var reportPath: String?

    var started: Date? { Fmt.date(startedAt) }
    var ended: Date? { endedAt.flatMap { Fmt.date($0) } }
    var isRunning: Bool { status == "running" }
    var isLive: Bool { mode == "live" }
    var countsValue: RunCounts { RunCounts.decode(counts) }
    var progressValue: RunProgress? { progress.flatMap { try? JSONDecoder().decode(RunProgress.self, from: Data($0.utf8)) } }
    var sourcesDetailValue: [SourceDetail] { sourcesDetail.flatMap { try? JSONDecoder().decode([SourceDetail].self, from: Data($0.utf8)) } ?? [] }
    var duration: TimeInterval? { guard let s = started, let e = ended else { return nil }; return e.timeIntervalSince(s) }
    var triggerLabel: String { switch trigger { case "schedule": "Scheduled"; case "app": "From the app"; default: "Manual" } }
    var sourcesLabel: String {
        sources.split(separator: ",").map { s in
            switch s { case "ats": "ATS"; case "itjobs": "itjobs"; case "composio": "Indeed/Composio"; case "emails": "emails"; case "discover", "discovery": "discovery"; case "spontaneous": "spontaneous"; default: String(s) }
        }.joined(separator: " · ")
    }
    static func placeholder(_ i: Int) -> Run {
        Run(id: "P\(i)", startedAt: "2026-11-29T01:00:00Z", endedAt: "2026-11-29T01:47:00Z", mode: "live", trigger: "schedule", sources: "ats", status: "succeeded")
    }
}

struct RunCounts: Codable, Hashable, Sendable {
    var fetched = 0, new = 0, screened = 0, accepted = 0, submitted = 0, queued = 0, skipped = 0, errors = 0, emailed = 0
    var dropped: [String: Int] = [:]
    var droppedTotal: Int { dropped.values.reduce(0, +) }
    init() {}
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        func int(_ k: Keys) -> Int { (try? c.decodeIfPresent(Int.self, forKey: k)) ?? 0 }
        fetched = int(.fetched); new = int(.new); screened = int(.screened); accepted = int(.accepted)
        submitted = int(.submitted); queued = int(.queued); skipped = int(.skipped); errors = int(.errors); emailed = int(.emailed)
        if let d = try? c.decodeIfPresent([String: Int].self, forKey: .dropped) { dropped = d }
        else if let n = try? c.decodeIfPresent(Int.self, forKey: .dropped) { dropped = n > 0 ? ["Dropped by rule or dedupe": n] : [:] }
    }
    enum Keys: String, CodingKey { case fetched, new, screened, accepted, submitted, queued, skipped, errors, emailed, dropped }
    static func decode(_ s: String?) -> RunCounts {
        guard let s, let v = try? JSONDecoder().decode(RunCounts.self, from: Data(s.utf8)) else { return RunCounts() }
        return v
    }
}

struct RunProgress: Codable, Hashable, Sendable {
    var step: String?
    var label: String?
    var done: Int?
    var total: Int?
    var current: String?
    var fraction: Double? { guard let d = done, let t = total, t > 0 else { return nil }; return min(1, Double(d) / Double(t)) }
}

struct SourceDetail: Codable, Hashable, Sendable, Identifiable {
    var source: String?
    var board: String?
    var found: Int?
    var afterPrefilter: Int?
    var id: String { (source ?? "") + (board ?? "") }
    enum CodingKeys: String, CodingKey { case source, board, found; case afterPrefilter = "after_prefilter" }
}

struct Company: Codable, FetchableRecord, PersistableRecord, Identifiable, Hashable, Sendable {
    static let databaseTableName = "companies"
    static let databaseColumnDecodingStrategy = DatabaseColumnDecodingStrategy.convertFromSnakeCase
    static let databaseColumnEncodingStrategy = DatabaseColumnEncodingStrategy.convertToSnakeCase
    var name: String
    var website: String?
    var city: String?
    var ats: String?
    var boardSlug: String?
    var limitCount: Int?
    var limitDays: Int?
    var limitSource: String?
    var skip: Bool
    var notes: String?
    var id: String { name }
}

struct CompanyRow: Identifiable, Hashable, Sendable {
    var company: Company
    var total: Int
    var submittedInWindow: Int
    var lastApplied: String?
    var statuses: [String: Int]
    var id: String { company.name }
    var limitText: String? {
        guard let n = company.limitCount, let d = company.limitDays else { return nil }
        return "\(submittedInWindow) of \(n) used in \(d) days"
    }
    var slotsLeft: Int? { company.limitCount.map { max(0, $0 - submittedInWindow) } }
    static func placeholder(_ i: Int) -> CompanyRow {
        CompanyRow(company: Company(name: "Company name", skip: false), total: 3, submittedInWindow: 1, lastApplied: nil, statuses: [:])
    }
}

struct AppEvent: Codable, FetchableRecord, PersistableRecord, Identifiable, Hashable, Sendable {
    static let databaseTableName = "events"
    static let databaseColumnDecodingStrategy = DatabaseColumnDecodingStrategy.convertFromSnakeCase
    static let databaseColumnEncodingStrategy = DatabaseColumnEncodingStrategy.convertToSnakeCase
    var id: Int64?
    var at: String
    var applicationId: String?
    var runId: String?
    var kind: String
    var title: String
    var detail: String?
    var data: String?
    var actor: String
    var date: Date? { Fmt.date(at) }
}

struct Question: Codable, FetchableRecord, PersistableRecord, Identifiable, Hashable, Sendable {
    static let databaseTableName = "questions"
    static let databaseColumnDecodingStrategy = DatabaseColumnDecodingStrategy.convertFromSnakeCase
    static let databaseColumnEncodingStrategy = DatabaseColumnEncodingStrategy.convertToSnakeCase
    var id: Int64?
    var applicationId: String
    var label: String
    var kind: String
    var options: String?
    var required: Bool
    var answer: String?
    var answeredAt: String?
    var saveAsStandard: Bool
    var optionList: [String] { options.flatMap { try? JSONDecoder().decode([String].self, from: Data($0.utf8)) } ?? [] }
    var isYesNo: Bool { kind == "yesno" }
    var choices: [String] { isYesNo && optionList.isEmpty ? ["Yes", "No"] : optionList }
}

struct EmailRecord: Codable, FetchableRecord, PersistableRecord, Identifiable, Hashable, Sendable {
    static let databaseTableName = "emails"
    static let databaseColumnDecodingStrategy = DatabaseColumnDecodingStrategy.convertFromSnakeCase
    static let databaseColumnEncodingStrategy = DatabaseColumnEncodingStrategy.convertToSnakeCase
    var id: Int64?
    var applicationId: String?
    var company: String?
    var toAddr: String
    var subject: String
    var language: String?
    var body: String
    var attachment: String?
    var status: String
    var error: String?
    var sentAt: String?
    var gmailId: String?
    static func placeholder(_ i: Int) -> EmailRecord {
        EmailRecord(id: Int64(i), company: "Company name", toAddr: "jobs@company.pt", subject: "Spontaneous application", language: "en", body: "", status: "sent", sentAt: "2026-11-29T01:00:00Z")
    }
}

struct Reply: Codable, FetchableRecord, PersistableRecord, Identifiable, Hashable, Sendable {
    static let databaseTableName = "replies"
    static let databaseColumnDecodingStrategy = DatabaseColumnDecodingStrategy.convertFromSnakeCase
    static let databaseColumnEncodingStrategy = DatabaseColumnEncodingStrategy.convertToSnakeCase
    var gmailId: String
    var threadId: String?
    var applicationId: String?
    var company: String?
    var fromAddr: String?
    var subject: String?
    var snippet: String?
    var receivedAt: String
    var category: String
    var gmailUrl: String?
    var seen: Bool
    var id: String { gmailId }
    var received: Date? { Fmt.date(receivedAt) }
    var categoryLabel: String {
        switch category { case "interview": "Interview"; case "assessment": "Coding test"; case "rejection": "Rejection"; case "received": "Received"; default: "Other" }
    }
    static func placeholder(_ i: Int) -> Reply {
        Reply(gmailId: "P\(i)", company: "Company", subject: "Subject", snippet: "Snippet of the message", receivedAt: "2026-11-29T01:00:00Z", category: "received", seen: false)
    }
}

struct DiscoveryItem: Codable, FetchableRecord, PersistableRecord, Identifiable, Hashable, Sendable {
    static let databaseTableName = "discovery"
    static let databaseColumnDecodingStrategy = DatabaseColumnDecodingStrategy.convertFromSnakeCase
    static let databaseColumnEncodingStrategy = DatabaseColumnEncodingStrategy.convertToSnakeCase
    var id: Int64?
    var company: String
    var city: String?
    var website: String?
    var summary: String?
    var iefp: Bool
    var routeType: String?
    var routeTarget: String?
    var postings: String?
    var status: String
    var source: String?
    var foundAt: String
    var runId: String?
    var postingList: [(title: String, url: String)] {
        guard let p = postings, let arr = try? JSONSerialization.jsonObject(with: Data(p.utf8)) as? [[String: Any]] else { return [] }
        return arr.compactMap { d in (d["title"] as? String).map { ($0, d["url"] as? String ?? "") } }
    }
    static func == (a: Self, b: Self) -> Bool { a.id == b.id && a.status == b.status && a.company == b.company }
    func hash(into h: inout Hasher) { h.combine(id) }
    static func placeholder(_ i: Int) -> DiscoveryItem {
        DiscoveryItem(id: Int64(i), company: "Company name", city: "Porto", summary: "What they do, in one short line", iefp: false, routeType: "email", status: "new", foundAt: "")
    }
}

struct PrefillField: Hashable, Sendable, Identifiable {
    var label: String
    var value: String
    var kind: String
    var id: String { label + value }
}

struct PrefillPlan: Hashable, Sendable {
    var url: String
    var fields: [PrefillField]
    var files: [String]
    var updatedAt: String
    static func parse(url: String, json: String, updatedAt: String) -> PrefillPlan {
        let obj = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any]
        let fields = (obj?["fields"] as? [[String: Any]] ?? []).compactMap { f -> PrefillField? in
            guard let l = f["label"] as? String else { return nil }
            return PrefillField(label: l, value: (f["value"] as? String) ?? "\(f["value"] ?? "")", kind: f["type"] as? String ?? "text")
        }
        let files = (obj?["files"] as? [[String: Any]] ?? []).compactMap { $0["label"] as? String }
        return PrefillPlan(url: url, fields: fields, files: files, updatedAt: updatedAt)
    }
}
