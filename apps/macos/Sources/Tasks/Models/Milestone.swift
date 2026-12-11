import Foundation

/// Where an unreached milestone sits on its project's roadmap.
enum MilestoneStage: String, Codable, CaseIterable, Sendable, Identifiable {
    /// The one milestone the project works toward right now (at most one per project)
    case now
    /// Up after Now, in roadmap order. A date only when it's real.
    case next
    /// Someday: never dated
    case later

    var id: String { rawValue }

    var title: String {
        switch self {
        case .now: return "Now"
        case .next: return "Next"
        case .later: return "Later"
        }
    }

    /// One line for the editor
    var hint: String {
        switch self {
        case .now: return "What you're finishing in this sprint or the next. One per project."
        case .next: return "Up after Now, in order. Add a date only if it's real."
        case .later: return "Someday. No date, no tasks needed."
        }
    }
}

/// A point on a project's roadmap: a name, a "done when" line and an optional target date.
/// Tasks join it through TaskItem.milestoneId; its progress is their done count. Nothing else is
/// stored, on purpose: no owners, estimates or dependencies.
struct Milestone: Identifiable, Codable, Equatable, Sendable {
    var id: UUID
    var title: String
    /// What has to be true for it to count as reached ("Guests pay with Apple Pay")
    var doneWhen: String
    /// Start of the target day; always nil in Later
    var targetDate: Date?
    var stage: MilestoneStage
    /// Set once reached; a reached milestone keeps its stage but no longer counts as Now/Next/Later
    var reachedAt: Date?
    var createdAt: Date

    init(id: UUID = UUID(), title: String, doneWhen: String = "", targetDate: Date? = nil,
         stage: MilestoneStage = .next, reachedAt: Date? = nil, createdAt: Date = Date()) {
        self.id = id
        self.title = title
        self.doneWhen = doneWhen
        self.stage = stage
        self.targetDate = stage == .later ? nil : targetDate
        self.reachedAt = reachedAt
        self.createdAt = createdAt
    }

    var isReached: Bool { reachedAt != nil }

    private enum CodingKeys: String, CodingKey { case id, title, doneWhen, targetDate, stage, reachedAt, createdAt }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        title = c.decode(.title, or: "Untitled milestone")
        doneWhen = c.decode(.doneWhen, or: "")
        stage = c.decode(.stage, or: .next)
        let date: Date? = c.decodeOptional(.targetDate)
        targetDate = stage == .later ? nil : date
        reachedAt = c.decodeOptional(.reachedAt)
        createdAt = c.decode(.createdAt, or: Date())
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(title, forKey: .title)
        try c.encode(doneWhen, forKey: .doneWhen)
        try c.encodeIfPresent(targetDate, forKey: .targetDate)
        try c.encode(stage, forKey: .stage)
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
    /// No target date (Later, or Next/Now without one)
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
    /// At most one unreached milestone in Now (the first wins; the others become the first Next),
    /// no dates in Later, and the list ordered reached first (oldest first), then Now, Next, Later,
    /// each keeping its relative order. One id once.
    static func normalized(_ milestones: [Milestone]) -> [Milestone] {
        var seen = Set<UUID>()
        var list = milestones.filter { seen.insert($0.id).inserted }
        var hasNow = false
        for i in list.indices {
            if list[i].stage == .later, list[i].targetDate != nil { list[i].targetDate = nil }
            guard !list[i].isReached, list[i].stage == .now else { continue }
            if hasNow { list[i].stage = .next } else { hasNow = true }
        }
        let reached = list.filter(\.isReached).sorted { ($0.reachedAt ?? .distantPast) < ($1.reachedAt ?? .distantPast) }
        let open = list.filter { !$0.isReached }
        return reached + MilestoneStage.allCases.flatMap { stage in open.filter { $0.stage == stage } }
    }

    static let riskWindowDays = 7
    static let riskDoneShare = 0.75

    static func health(_ milestone: Milestone, done: Int, total: Int, today: Date, calendar: Calendar = .current) -> MilestoneHealth {
        if milestone.isReached { return .reached }
        guard let target = milestone.targetDate, milestone.stage != .later else { return .undated }
        let start = calendar.startOfDay(for: today)
        let targetDay = calendar.startOfDay(for: target)
        if targetDay < start { return .overdue }
        let daysLeft = calendar.dateComponents([.day], from: start, to: targetDay).day ?? 0
        let share = total == 0 ? 0 : Double(done) / Double(total)
        if daysLeft <= riskWindowDays, share < riskDoneShare { return .atRisk }
        return .onTrack
    }
}
