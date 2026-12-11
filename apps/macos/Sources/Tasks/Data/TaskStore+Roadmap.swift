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
    let reached: [MilestoneSummary]
    let now: MilestoneSummary?
    let next: [MilestoneSummary]
    let later: [MilestoneSummary]

    var id: UUID { project.id }
    var isEmpty: Bool { reached.isEmpty && now == nil && next.isEmpty && later.isEmpty }
    var open: [MilestoneSummary] { (now.map { [$0] } ?? []) + next + later }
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
            now: open.first { $0.milestone.stage == .now },
            next: open.filter { $0.milestone.stage == .next },
            later: open.filter { $0.milestone.stage == .later }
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

    /// Adds a milestone to the end of its stage. A new Now moves the current one to the front of
    /// Next. With `labelId`, the project's open tasks with that label join it. One undo step.
    /// Returns its id, or nil for a blank title or a missing project.
    @discardableResult
    func addMilestone(to projectId: UUID, title: String, doneWhen: String = "", stage: MilestoneStage = .next,
                      targetDate: Date? = nil, labelId: UUID? = nil, now: Date = Date()) -> UUID? {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, project(projectId) != nil else { return nil }
        let milestone = Milestone(title: title, doneWhen: doneWhen.trimmingCharacters(in: .whitespacesAndNewlines),
                                  targetDate: targetDate.map { Calendar.current.startOfDay(for: $0) },
                                  stage: stage, createdAt: now)
        mutate("Add milestone") { ws in
            guard let p = ws.projects.firstIndex(where: { $0.id == projectId }) else { return }
            if stage == .now { Self.demoteNow(in: &ws.projects[p].milestones) }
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

    /// Edits the name, "done when" and target date (typing shares one undo step per milestone).
    func updateMilestone(_ id: UUID, in projectId: UUID, title: String? = nil, doneWhen: String? = nil,
                         targetDate: Date?? = nil) {
        mutate("Edit milestone", coalesce: "milestone-\(id)") { ws in
            Self.change(id, in: projectId, &ws) { m in
                if let title {
                    let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { m.title = trimmed }
                }
                if let doneWhen { m.doneWhen = doneWhen.trimmingCharacters(in: .whitespacesAndNewlines) }
                if let targetDate, m.stage != .later { m.targetDate = targetDate.map { Calendar.current.startOfDay(for: $0) } }
            }
        }
    }

    /// Moves it to Now, Next or Later. Into Now, the current Now goes to the front of Next; into
    /// Later, it loses its date. A reached one opens again.
    func setMilestoneStage(_ id: UUID, in projectId: UUID, _ stage: MilestoneStage) {
        mutate("Move milestone to \(stage.title)") { ws in
            guard let p = ws.projects.firstIndex(where: { $0.id == projectId }),
                  let i = ws.projects[p].milestones.firstIndex(where: { $0.id == id }) else { return }
            var m = ws.projects[p].milestones.remove(at: i)
            if stage == .now { Self.demoteNow(in: &ws.projects[p].milestones) }
            m.stage = stage
            m.reachedAt = nil
            if stage == .later { m.targetDate = nil }
            // Into Now: first; elsewhere: last of its stage
            if stage == .now { ws.projects[p].milestones.insert(m, at: 0) } else { ws.projects[p].milestones.append(m) }
            ws.projects[p].milestones = MilestoneRules.normalized(ws.projects[p].milestones)
        }
    }

    /// Marks it reached. When it was Now, the first Next takes its place. One undo step.
    func reachMilestone(_ id: UUID, in projectId: UUID, now: Date = Date()) {
        mutate("Reach milestone") { ws in
            guard let p = ws.projects.firstIndex(where: { $0.id == projectId }),
                  let i = ws.projects[p].milestones.firstIndex(where: { $0.id == id }),
                  !ws.projects[p].milestones[i].isReached else { return }
            let wasNow = ws.projects[p].milestones[i].stage == .now
            ws.projects[p].milestones[i].reachedAt = now
            if wasNow, let next = ws.projects[p].milestones.firstIndex(where: { !$0.isReached && $0.stage == .next }) {
                ws.projects[p].milestones[next].stage = .now
            }
            ws.projects[p].milestones = MilestoneRules.normalized(ws.projects[p].milestones)
        }
    }

    /// Takes the reached mark off; it goes back to Next (or Now when the project has none).
    func reopenMilestone(_ id: UUID, in projectId: UUID) {
        mutate("Reopen milestone") { ws in
            guard let p = ws.projects.firstIndex(where: { $0.id == projectId }),
                  let i = ws.projects[p].milestones.firstIndex(where: { $0.id == id }) else { return }
            let hasNow = ws.projects[p].milestones.contains { !$0.isReached && $0.stage == .now }
            ws.projects[p].milestones[i].reachedAt = nil
            ws.projects[p].milestones[i].stage = hasNow ? .next : .now
            ws.projects[p].milestones = MilestoneRules.normalized(ws.projects[p].milestones)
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

    /// Drag and drop: puts it in `stage`, just before `before` (a milestone of the same project in
    /// that stage), or at the end of the stage. Into Now, the current Now goes to the front of
    /// Next; into Later, it loses its date. A reached one opens again. One undo step.
    func placeMilestone(_ id: UUID, in projectId: UUID, stage: MilestoneStage, before: UUID? = nil) {
        guard id != before else { return }
        mutate("Move milestone") { ws in
            guard let p = ws.projects.firstIndex(where: { $0.id == projectId }),
                  let i = ws.projects[p].milestones.firstIndex(where: { $0.id == id }) else { return }
            var m = ws.projects[p].milestones.remove(at: i)
            if stage == .now, m.stage != .now || m.isReached { Self.demoteNow(in: &ws.projects[p].milestones) }
            m.stage = stage
            m.reachedAt = nil
            if stage == .later { m.targetDate = nil }
            var list = ws.projects[p].milestones
            if let before, let at = list.firstIndex(where: { $0.id == before && !$0.isReached && $0.stage == stage }) {
                list.insert(m, at: at)
            } else if let lastPeer = list.lastIndex(where: { !$0.isReached && $0.stage == stage }) {
                list.insert(m, at: lastPeer + 1)
            } else {
                list.append(m)
            }
            ws.projects[p].milestones = MilestoneRules.normalized(list)
        }
    }

    /// Timeline drag: a new target date (the day it lands on). Not for Later or reached ones.
    func moveMilestoneDate(_ id: UUID, in projectId: UUID, to date: Date) {
        mutate("Move milestone date") { ws in
            Self.change(id, in: projectId, &ws) { m in
                guard m.stage != .later, !m.isReached else { return }
                m.targetDate = Calendar.current.startOfDay(for: date)
            }
        }
    }

    /// Moves it up (-1) or down (+1) within its stage.
    func moveMilestone(_ id: UUID, in projectId: UUID, by offset: Int) {
        mutate("Reorder milestones") { ws in
            guard let p = ws.projects.firstIndex(where: { $0.id == projectId }),
                  let i = ws.projects[p].milestones.firstIndex(where: { $0.id == id }) else { return }
            let m = ws.projects[p].milestones[i]
            let peers = ws.projects[p].milestones.indices.filter {
                let o = ws.projects[p].milestones[$0]
                return o.isReached == m.isReached && o.stage == m.stage
            }
            guard let at = peers.firstIndex(of: i), peers.indices.contains(at + offset) else { return }
            ws.projects[p].milestones.swapAt(i, peers[at + offset])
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

    private static func demoteNow(in milestones: inout [Milestone]) {
        for i in milestones.indices where !milestones[i].isReached && milestones[i].stage == .now {
            milestones[i].stage = .next
            // To the front of Next
            let m = milestones.remove(at: i)
            let firstNext = milestones.firstIndex { !$0.isReached && $0.stage == .next } ?? milestones.endIndex
            milestones.insert(m, at: firstNext)
            return
        }
    }

    private static func change(_ id: UUID, in projectId: UUID, _ ws: inout Workspace, _ body: (inout Milestone) -> Void) {
        guard let p = ws.projects.firstIndex(where: { $0.id == projectId }),
              let i = ws.projects[p].milestones.firstIndex(where: { $0.id == id }) else { return }
        body(&ws.projects[p].milestones[i])
    }
}
