import Foundation

enum Fmt {
    static func date(_ s: String) -> Date? { try? Date(s, strategy: .iso8601) }
    static func iso(_ d: Date = .now) -> String { d.formatted(.iso8601) }
    static func day(_ s: String) -> Date? { try? Date(s + "T12:00:00Z", strategy: .iso8601) }

    private static let gb = Locale(identifier: "en_GB")
    static func dayMonth(_ d: Date) -> String { d.formatted(Date.FormatStyle(locale: gb).day().month(.abbreviated)) }
    static func time(_ d: Date) -> String { d.formatted(Date.FormatStyle(locale: gb).hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)) }
    static func weekdayDayMonth(_ d: Date) -> String { d.formatted(Date.FormatStyle(locale: gb).weekday(.abbreviated).day().month(.abbreviated)) }
    static func longDay(_ d: Date) -> String { d.formatted(Date.FormatStyle(locale: gb).weekday(.wide).day().month(.wide)) }
    static func interview(_ d: Date) -> String { "\(weekdayDayMonth(d)), \(time(d))" }

    /// "7 h", "2 d", "just now"
    static func age(_ s: String?, now: Date = .now) -> String {
        guard let s, let d = date(s) else { return "" }
        let m = Int(now.timeIntervalSince(d) / 60)
        if m < 2 { return "now" }
        if m < 60 { return "\(m) min" }
        if m < 24 * 60 { return "\(m / 60) h" }
        return "\(m / 1440) d"
    }
    static func agoText(_ s: String?, now: Date = .now) -> String {
        let a = age(s, now: now); return a == "now" || a.isEmpty ? "just now" : "\(a) ago"
    }
    static func dateOrDay(_ d: Date?, now: Date = .now) -> String {
        guard let d else { return "" }
        if Calendar.current.isDate(d, inSameDayAs: now) { return "Today, \(time(d))" }
        return "\(dayMonth(d)), \(time(d))"
    }
    static func duration(_ t: TimeInterval?) -> String {
        guard let t else { return "" }
        let m = Int((t / 60).rounded())
        if m < 1 { return "\(Int(t)) s" }
        if m < 60 { return "\(m) min" }
        return "\(m / 60) h \(m % 60) min"
    }
    static func closes(_ d: Date?) -> String? { d.map { "Closes \(dayMonth($0))" } }
    static func daysUntil(_ d: Date?, now: Date = .now) -> Int? {
        guard let d else { return nil }
        return Calendar.current.dateComponents([.day], from: Calendar.current.startOfDay(for: now), to: Calendar.current.startOfDay(for: d)).day
    }
}
