import SwiftUI
import Charts
import GRDB

struct StatsData: Sendable {
    var repliedIDs: Set<String> = []
    var avgClearHours: Double?
}

struct DayPoint: Identifiable { let id = UUID(); var day: Date; var series: String; var count: Int }
struct NamedCount: Identifiable { var id: String { name }; var name: String; var count: Int }

struct StatsView: View {
    @Environment(AppModel.self) private var model
    @State private var data: StatsData?
    @State private var bucket = "day"

    private let submittedSet: Set<String> = ["submitted", "interview", "assessment", "rejected", "offer"]

    var body: some View {
        let apps = model.apps
        let loading = !model.appsLoaded || data == nil
        ScrollView {
            if model.appsLoaded && apps.isEmpty {
                EmptyState(symbol: "chart.bar", title: "Nothing to chart yet", message: "Stats appear after the pipeline has processed some applications.").frame(height: 420)
            } else {
                VStack(spacing: 16) {
                    HStack(spacing: 12) {
                        tile("Applications", "\(apps.count)")
                        tile("Submitted", "\(apps.filter { submittedSet.contains($0.status) }.count)", tint: Theme.ok)
                        tile("Response rate", rate(apps))
                        tile("Interviews", "\(apps.filter { $0.status == "interview" || $0.status == "offer" || $0.interviewAt != nil }.count)", tint: Theme.intv)
                        tile("Avg. time to clear a to-do", clearText)
                    }
                    perDay(apps)
                    // Both cards take the taller one's height, so the row reads as one unit.
                    HStack(alignment: .top, spacing: 16) { funnel(apps); bySource(apps) }.fixedSize(horizontal: false, vertical: true)
                    byType(apps)
                }
                .padding(20)
                .skeleton(loading)
            }
        }
        .navigationSubtitle("Calm numbers, last 30 days where it matters")
        .task(id: model.apps.count) { await loadExtras() }
    }

    private var clearText: String {
        guard let h = data?.avgClearHours else { return "–" }
        return h < 1 ? "\(Int(h * 60)) min" : h < 48 ? String(format: "%.1f h", h) : String(format: "%.1f d", h / 24)
    }
    private func rate(_ apps: [Application]) -> String {
        let sub = apps.filter { submittedSet.contains($0.status) }.count
        guard sub > 0, let d = data else { return "–" }
        return "\(Int((Double(d.repliedIDs.count) / Double(sub) * 100).rounded()))%"
    }

    private func tile(_ t: String, _ v: String, tint: Color = Theme.fg) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(v).font(.system(size: 26, weight: .bold, design: .rounded)).foregroundStyle(tint).contentTransition(.numericText()).lineLimit(1).minimumScaleFactor(0.7)
            Text(t).font(.system(size: 12.5)).foregroundStyle(Theme.fg2).lineLimit(2, reservesSpace: true)
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .leading).card(radius: 16)
    }

    // MARK: Charts

    private func perDay(_ apps: [Application]) -> some View {
        let cal = Calendar.current
        let weekly = bucket == "week"
        let start = cal.startOfDay(for: .now.addingTimeInterval(-Double(weekly ? 83 : 29) * 86400))
        var buckets: [String: [Date: Int]] = ["Submitted": [:], "Queued": [:]]
        for a in apps {
            guard let d = a.createdDate, d >= start else { continue }
            let key = weekly ? (cal.dateInterval(of: .weekOfYear, for: d)?.start ?? d) : cal.startOfDay(for: d)
            if submittedSet.contains(a.status) { buckets["Submitted", default: [:]][key, default: 0] += 1 }
            else if a.isTodo { buckets["Queued", default: [:]][key, default: 0] += 1 }
        }
        let pts = buckets.flatMap { s, m in m.map { DayPoint(day: $0.key, series: s, count: $0.value) } }
        return VStack(alignment: .leading, spacing: 12) {
            HStack { Text(weekly ? "Applications per week" : "Applications per day").font(.system(size: 15, weight: .semibold)); Spacer()
                LensPicker(items: [("day", "Day"), ("week", "Week")], selection: $bucket, compact: true) }
            if pts.isEmpty { Text("No applications in this period.").font(.system(size: 13)).foregroundStyle(Theme.fg2).frame(height: 160) }
            else {
                Chart(pts) { p in
                    BarMark(x: .value("Day", p.day, unit: weekly ? .weekOfYear : .day), y: .value("Applications", p.count)).foregroundStyle(by: .value("Type", p.series)).cornerRadius(3)
                }
                .chartForegroundStyleScale(["Submitted": Color.green.opacity(0.85), "Queued": Color.orange.opacity(0.85)])
                .chartXAxis { AxisMarks(values: .stride(by: weekly ? .weekOfYear : .day, count: weekly ? 2 : 7)) { AxisValueLabel(format: .dateTime.day().month(.abbreviated)); AxisGridLine().foregroundStyle(Theme.line) } }
                .chartYAxis { AxisMarks { AxisValueLabel(); AxisGridLine().foregroundStyle(Theme.line) } }
                .chartLegend(position: .top, alignment: .trailing)
                .frame(height: 200)
                .animation(Motion.a(.smooth), value: bucket)
            }
        }
        .padding(20).card()
    }

    private func funnel(_ apps: [Application]) -> some View {
        let found = max(model.runs.reduce(0) { $0 + $1.countsValue.new }, apps.count)
        let steps: [NamedCount] = [
            .init(name: "Found", count: found),
            .init(name: "Accepted", count: apps.filter { $0.screenDecision == "accept" || submittedSet.contains($0.status) || $0.isTodo }.count),
            .init(name: "Submitted", count: apps.filter { submittedSet.contains($0.status) }.count),
            .init(name: "Replied", count: data?.repliedIDs.count ?? 0),
            .init(name: "Interview", count: apps.filter { $0.status == "interview" || $0.status == "offer" || $0.interviewAt != nil }.count),
        ]
        return VStack(alignment: .leading, spacing: 12) {
            Text("Funnel").font(.system(size: 15, weight: .semibold))
            Chart(steps) { s in
                BarMark(x: .value("Count", s.count), y: .value("Step", s.name), height: .ratio(0.55)).foregroundStyle(Theme.sel.opacity(0.85)).cornerRadius(4)
                    .annotation(position: .trailing) { Text("\(s.count)").font(.system(size: 11)).foregroundStyle(Theme.fg2) }
            }
            .chartYScale(domain: steps.map(\.name)).chartXAxis(.hidden).chartYAxis { AxisMarks(position: .leading) { AxisValueLabel() } }
            .frame(height: CGFloat(steps.count) * 40)
        }
        .padding(20).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).card()
    }

    private func bySource(_ apps: [Application]) -> some View {
        let counts = Dictionary(grouping: apps, by: { $0.sourceLabel.isEmpty ? "Other" : $0.sourceLabel }).map { NamedCount(name: $0.key, count: $0.value.count) }.sorted { $0.count > $1.count }.prefix(8)
        return VStack(alignment: .leading, spacing: 12) {
            Text("By source").font(.system(size: 15, weight: .semibold))
            Chart(Array(counts)) { s in
                BarMark(x: .value("Count", s.count), y: .value("Source", s.name), height: .ratio(0.55)).foregroundStyle(Theme.acc.opacity(0.75)).cornerRadius(4)
                    .annotation(position: .trailing) { Text("\(s.count)").font(.system(size: 11)).foregroundStyle(Theme.fg2) }
            }
            .chartYScale(domain: counts.map(\.name)).chartXAxis(.hidden).chartYAxis { AxisMarks(position: .leading) { AxisValueLabel() } }
            // Same height per bar as the funnel, so bars stay bars however many sources there are.
            .frame(height: CGFloat(max(counts.count, 1)) * 40)
        }
        .padding(20).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).card()
    }

    private func byType(_ apps: [Application]) -> some View {
        let counts = Dictionary(grouping: apps, by: \.typeLabel).map { NamedCount(name: $0.key, count: $0.value.count) }.sorted { $0.count > $1.count }
        return HStack(spacing: 24) {
            Chart(counts) { c in
                SectorMark(angle: .value("Count", c.count), innerRadius: .ratio(0.62), angularInset: 2).cornerRadius(4).foregroundStyle(by: .value("Type", c.name))
            }
            .chartForegroundStyleScale(range: [Theme.sel.opacity(0.85), Color.teal.opacity(0.8), Color.purple.opacity(0.75), Color.orange.opacity(0.8)])
            .chartLegend(.hidden).frame(width: 150, height: 150)
            VStack(alignment: .leading, spacing: 8) {
                Text("By type").font(.system(size: 15, weight: .semibold))
                ForEach(counts) { c in HStack { Text(c.name).font(.system(size: 13)); Spacer(); Text("\(c.count)").font(.system(size: 13, weight: .semibold)).monospacedDigit() }.frame(maxWidth: 260) }
            }
            Spacer()
        }
        .padding(20).card()
    }

    private func loadExtras() async {
        let d: StatsData? = await model.read { db in
            var s = StatsData()
            s.repliedIDs = Set(try String.fetchAll(db, sql: "SELECT DISTINCT application_id FROM replies WHERE application_id IS NOT NULL AND category != 'received'"))
            s.avgClearHours = try Double.fetchOne(db, sql: """
                SELECT AVG((julianday(e2.at) - julianday(e1.at)) * 24.0) FROM events e1
                JOIN events e2 ON e2.application_id = e1.application_id AND e2.kind IN ('submitted','skipped') AND e2.actor IN ('app','user') AND e2.at > e1.at
                WHERE e1.kind = 'queued'
                """)
            return s
        }
        animate { data = d ?? StatsData() }
    }
}
