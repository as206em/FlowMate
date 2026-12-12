import Foundation

/// A milestone with what the roadmap screens show about it.
struct MilestoneSummary: Identifiable, Equatable {
    let milestone: Milestone
    let projectId: UUID
    /// Tasks counting toward it (canceled ones left out) and how many of them are done
    let done: Int
    let total: Int
    let health: MilestoneHealth

    var id: UUID { milestone.id }
    var fraction: Double { total == 0 ? 0 : Double(done) / Double(total) }
    /// "7 of 9 tasks", "No tasks yet"
    var progressLabel: String { total == 0 ? "No tasks yet" : "\(done) of \(total) tasks" }
}

/// A project's roadmap, split the way every screen shows it.
struct ProjectRoadmap: Identifiable, Equatable {
    let project: Project
    /// Oldest first
    let reached: [MilestoneSummary]
    /// Unreached, dated, by date (overdue ones first)
    let upcoming: [MilestoneSummary]
    /// Unreached without a date (made before dates were required)
    let undated: [MilestoneSummary]

    var id: UUID { project.id }
    var isEmpty: Bool { reached.isEmpty && upcoming.isEmpty && undated.isEmpty }
    var open: [MilestoneSummary] { upcoming + undated }
    /// The first unreached dated milestone: what the project works toward now
    var nextUp: MilestoneSummary? { upcoming.first }
}

// Roadmaps: milestones per project and the tasks that count toward them
extension TaskStore {
    // MARK: - Queries

    func milestones(of projectId: UUID) -> [Milestone] { project(projectId)?.milestones ?? [] }

    func milestone(_ id: UUID, in projectId: UUID) -> Milestone? {
        milestones(of: projectId).first { $0.id == id }
    }

    /// The milestone a task counts toward, if any
    func milestone(of task: TaskItem) -> Milestone? {
        task.milestoneId.flatMap { milestone($0, in: task.projectId) }
    }

    /// Tasks of the milestone, canceled ones left out, in the project's list order
    func tasks(ofMilestone id: UUID, in projectId: UUID) -> [TaskItem] {
        tasks(of: projectId).filter { $0.milestoneId == id && !$0.isCanceled }
            .sorted { $0.sortIndex < $1.sortIndex }
    }

    func summary(_ milestone: Milestone, in projectId: UUID, today: Date = Date()) -> MilestoneSummary {
        let tasks = tasks(ofMilestone: milestone.id, in: projectId)
        let done = tasks.filter(\.isDone).count
        return MilestoneSummary(milestone: milestone, projectId: projectId, done: done, total: tasks.count,
                                health: MilestoneRules.health(milestone, done: done, total: tasks.count, today: today))
    }

    func roadmap(of projectId: UUID, today: Date = Date()) -> ProjectRoadmap? {
        guard let project = project(projectId) else { return nil }
        let all = project.milestones.map { summary($0, in: projectId, today: today) }
        let open = all.filter { !$0.milestone.isReached }
        return ProjectRoadmap(
            project: project,
            reached: all.filter { $0.milestone.isReached },
            upcoming: open.filter { $0.milestone.targetDate != nil },
            undated: open.filter { $0.milestone.targetDate == nil }
        )
    }

    /// Every active project's roadmap, in sidebar order
    func roadmaps(today: Date = Date()) -> [ProjectRoadmap] {
        projects.compactMap { roadmap(of: $0.id, today: today) }
    }

    /// Milestones a task can join: its project's unreached ones, plus the one it has
    func milestoneChoices(for task: TaskItem) -> [Milestone] {
        milestones(of: task.projectId).filter { !$0.isReached || $0.id == task.milestoneId }
    }

    // MARK: - Changes

    /// Adds a milestone on its date, in `colorHex` or a color its neighbors don't have. With
    /// `labelId`, the project's open tasks with that label join it. One undo step. Returns its id,
    /// or nil for a blank title or a missing project.
    @discardableResult
    func addMilestone(to projectId: UUID, title: String, doneWhen: String = "", targetDate: Date?,
                      colorHex: UInt32? = nil, labelId: UUID? = nil, now: Date = Date()) -> UUID? {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, let project = project(projectId) else { return nil }
        let day = targetDate.map { Calendar.current.startOfDay(for: $0) }
        let milestone = Milestone(title: title, doneWhen: doneWhen.trimmingCharacters(in: .whitespacesAndNewlines),
                                  targetDate: day,
                                  colorHex: colorHex ?? MilestoneRules.freshColor(for: day, among: project.milestones),
                                  createdAt: now)
        mutate("Add milestone") { ws in
            guard let p = ws.projects.firstIndex(where: { $0.id == projectId }) else { return }
            ws.projects[p].milestones.append(milestone)
            ws.projects[p].milestones = MilestoneRules.normalized(ws.projects[p].milestones)
            guard let labelId else { return }
            for i in ws.tasks.indices where ws.tasks[i].projectId == projectId && !ws.tasks[i].isClosed
                && ws.tasks[i].labelIds.contains(labelId) && ws.tasks[i].milestoneId == nil {
                ws.tasks[i].milestoneId = milestone.id
                ws.tasks[i].updatedAt = now
            }
        }
        return milestone.id
    }

    /// Edits the name, "done when", date and color (typing shares one undo step per milestone).
    /// A date can be set or moved, never taken away.
    func updateMilestone(_ id: UUID, in projectId: UUID, title: String? = nil, doneWhen: String? = nil,
                         targetDate: Date? = nil, colorHex: UInt32? = nil) {
        mutate("Edit milestone", coalesce: "milestone-\(id)") { ws in
            Self.change(id, in: projectId, &ws) { m in
                if let title {
                    let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { m.title = trimmed }
                }
                if let doneWhen { m.doneWhen = doneWhen.trimmingCharacters(in: .whitespacesAndNewlines) }
                if let targetDate { m.targetDate = Calendar.current.startOfDay(for: targetDate) }
                if let colorHex { m.colorHex = colorHex }
            }
            Self.reorder(projectId, &ws)
        }
    }

    /// Marks it reached. One undo step.
    func reachMilestone(_ id: UUID, in projectId: UUID, now: Date = Date()) {
        mutate("Reach milestone") { ws in
            Self.change(id, in: projectId, &ws) { m in if m.reachedAt == nil { m.reachedAt = now } }
            Self.reorder(projectId, &ws)
        }
    }

    /// Takes the reached mark off; it goes back on the roadmap by its date.
    func reopenMilestone(_ id: UUID, in projectId: UUID) {
        mutate("Reopen milestone") { ws in
            Self.change(id, in: projectId, &ws) { m in m.reachedAt = nil }
            Self.reorder(projectId, &ws)
        }
    }

    /// Deletes it; its tasks stay, with no milestone. One undo step.
    func deleteMilestone(_ id: UUID, in projectId: UUID) {
        mutate("Delete milestone") { ws in
            guard let p = ws.projects.firstIndex(where: { $0.id == projectId }) else { return }
            ws.projects[p].milestones.removeAll { $0.id == id }
            for i in ws.tasks.indices where ws.tasks[i].milestoneId == id { ws.tasks[i].milestoneId = nil }
        }
    }

    /// Timeline drag: a new date (the day it lands on). Not for reached ones.
    func moveMilestoneDate(_ id: UUID, in projectId: UUID, to date: Date) {
        mutate("Move milestone date") { ws in
            Self.change(id, in: projectId, &ws) { m in
                guard !m.isReached else { return }
                m.targetDate = Calendar.current.startOfDay(for: date)
            }
            Self.reorder(projectId, &ws)
        }
    }

    /// Puts the tasks in a milestone of their project (nil takes them out). Tasks of another
    /// project are left alone. One undo step.
    func setMilestone(_ ids: [UUID], _ milestoneId: UUID?, now: Date = Date()) {
        let ids = Set(ids)
        mutate("Change milestone") { ws in
            for i in ws.tasks.indices where ids.contains(ws.tasks[i].id) && ws.tasks[i].milestoneId != milestoneId {
                if let milestoneId, !(ws.projects.first { $0.id == ws.tasks[i].projectId }?.milestones.contains { $0.id == milestoneId } ?? false) {
                    continue
                }
                ws.tasks[i].milestoneId = milestoneId
                ws.tasks[i].updatedAt = now
            }
        }
    }

    // MARK: - Helpers

    private static func reorder(_ projectId: UUID, _ ws: inout Workspace) {
        guard let p = ws.projects.firstIndex(where: { $0.id == projectId }) else { return }
        ws.projects[p].milestones = MilestoneRules.normalized(ws.projects[p].milestones)
    }

    private static func change(_ id: UUID, in projectId: UUID, _ ws: inout Workspace, _ body: (inout Milestone) -> Void) {
        guard let p = ws.projects.firstIndex(where: { $0.id == projectId }),
              let i = ws.projects[p].milestones.firstIndex(where: { $0.id == id }) else { return }
        body(&ws.projects[p].milestones[i])
    }
}
