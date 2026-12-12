import Foundation

/// A dated step on a project's roadmap: a name, a "done when" line, the day it should be reached
/// and its own color. Tasks join it through TaskItem.milestoneId; its progress is their done
/// count. The roadmap is ordered by date: no stages, no manual order. Nothing else is stored, on
/// purpose: no owners, estimates or dependencies.
struct Milestone: Identifiable, Codable, Equatable, Sendable {
    var id: UUID
    var title: String
    /// What has to be true for it to count as reached ("Guests pay with Apple Pay")
    var doneWhen: String
    /// Start of the target day. Every new milestone has one; nil only on milestones made before
    /// dates were required (the roadmap asks for their date).
    var targetDate: Date?
    /// Its color on the roadmap (one of MilestoneRules.palette); nil until normalized picks one
    var colorHex: UInt32?
    /// Set once reached
    var reachedAt: Date?
    var createdAt: Date

    init(id: UUID = UUID(), title: String, doneWhen: String = "", targetDate: Date? = nil,
         colorHex: UInt32? = nil, reachedAt: Date? = nil, createdAt: Date = Date()) {
        self.id = id
        self.title = title
        self.doneWhen = doneWhen
        self.targetDate = targetDate
        self.colorHex = colorHex
        self.reachedAt = reachedAt
        self.createdAt = createdAt
    }

    var isReached: Bool { reachedAt != nil }

    // `stage` was Now / Next / Later before milestones were dated steps: read and ignored
    private enum CodingKeys: String, CodingKey { case id, title, doneWhen, targetDate, colorHex, reachedAt, createdAt }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        title = c.decode(.title, or: "Untitled milestone")
        doneWhen = c.decode(.doneWhen, or: "")
        targetDate = c.decodeOptional(.targetDate)
        colorHex = c.decodeOptional(.colorHex)
        reachedAt = c.decodeOptional(.reachedAt)
        createdAt = c.decode(.createdAt, or: Date())
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(title, forKey: .title)
        try c.encode(doneWhen, forKey: .doneWhen)
        try c.encodeIfPresent(targetDate, forKey: .targetDate)
        try c.encodeIfPresent(colorHex, forKey: .colorHex)
        try c.encodeIfPresent(reachedAt, forKey: .reachedAt)
        try c.encode(createdAt, forKey: .createdAt)
    }
}

/// How a milestone stands against its target date. No time maths: only tasks done and the date.
enum MilestoneHealth: Equatable, Sendable {
    case reached
    case onTrack
    /// Due within a week with under three quarters of its tasks done
    case atRisk
    /// The target date has passed
    case overdue
    /// No target date (made before dates were required)
    case undated

    var title: String {
        switch self {
        case .reached: return "Reached"
        case .onTrack: return "On track"
        case .atRisk: return "At risk"
        case .overdue: return "Overdue"
        case .undated: return "No date"
        }
    }
}

/// Keeps a project's milestone list in shape.
enum MilestoneRules {
    /// The milestone colors: told apart by lightness as well as hue
    static let palette: [UInt32] = [0x2F6FDB, 0x7C5CE0, 0x0E9F8E, 0xD08A00, 0xD6457E, 0x5B6472]

    /// Reached first (oldest first), then open ones by date (undated last, by creation), one id
    /// once, and a color on each: a missing one gets a palette color its neighbor doesn't have.
    static func normalized(_ milestones: [Milestone]) -> [Milestone] {
        var seen = Set<UUID>()
        let list = milestones.filter { seen.insert($0.id).inserted }
        let reached = list.filter(\.isReached).sorted { ($0.reachedAt ?? .distantPast) < ($1.reachedAt ?? .distantPast) }
        let open = list.filter { !$0.isReached }.sorted(by: dateOrder)
        var result = reached + open
        // Colors follow date order, so a neighbor on the line never shares one
        let byDate = result.indices.sorted { dateOrder(result[$0], result[$1]) }
        var previous: UInt32?
        for (n, i) in byDate.enumerated() {
            if result[i].colorHex == nil {
                var pick = palette[n % palette.count]
                if pick == previous { pick = palette[(n + 1) % palette.count] }
                result[i].colorHex = pick
            }
            previous = result[i].colorHex
        }
        return result
    }

    /// By target date (undated last), then by creation
    static func dateOrder(_ a: Milestone, _ b: Milestone) -> Bool {
        switch (a.targetDate, b.targetDate) {
        case let (x?, y?) where x != y: return x < y
        case (_?, nil): return true
        case (nil, _?): return false
        default: return a.createdAt < b.createdAt
        }
    }

    /// A color for a new milestone on `date`: one neither date-order neighbor has
    static func freshColor(for date: Date?, among milestones: [Milestone]) -> UInt32 {
        let probe = Milestone(title: "", targetDate: date, createdAt: .distantFuture)
        let sorted = milestones.sorted(by: dateOrder)
        let at = sorted.firstIndex { dateOrder(probe, $0) } ?? sorted.endIndex
        let neighbors = Set([at > 0 ? sorted[at - 1].colorHex : nil, at < sorted.endIndex ? sorted[at].colorHex : nil].compactMap { $0 })
        let used = Set(milestones.compactMap(\.colorHex))
        return palette.first { !used.contains($0) } ?? palette.first { !neighbors.contains($0) } ?? palette[0]
    }

    static let riskWindowDays = 7
    static let riskDoneShare = 0.75

    static func health(_ milestone: Milestone, done: Int, total: Int, today: Date, calendar: Calendar = .current) -> MilestoneHealth {
        if milestone.isReached { return .reached }
        guard let target = milestone.targetDate else { return .undated }
        let start = calendar.startOfDay(for: today)
        let targetDay = calendar.startOfDay(for: target)
        if targetDay < start { return .overdue }
        let daysLeft = calendar.dateComponents([.day], from: start, to: targetDay).day ?? 0
        let share = total == 0 ? 0 : Double(done) / Double(total)
        if total > 0, daysLeft <= riskWindowDays, share < riskDoneShare { return .atRisk }
        return .onTrack
    }
}
