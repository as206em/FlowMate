import XCTest
@testable import FlowMate

/// Roadmaps: milestones per project (Milestone, MilestoneRules, TaskStore+Roadmap).
@MainActor
final class RoadmapTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func makeStore() async -> (TaskStore, UUID) {
        let store = TaskStore(repository: InMemoryWorkspaceRepository(.empty), saveDelay: 0.05)
        await store.load()
        let pid = store.addProject(name: "Liloix", now: t0)!
        return (store, pid)
    }

    private func day(_ n: Int) -> Date { Calendar.current.date(byAdding: .day, value: n, to: Calendar.current.startOfDay(for: t0))! }

    func testOrderedByDate() async {
        let (store, pid) = await makeStore()
        let late = store.addMilestone(to: pid, title: "Switch traffic", targetDate: day(30))!
        let early = store.addMilestone(to: pid, title: "Deploy", targetDate: day(5))!
        let mid = store.addMilestone(to: pid, title: "UX/UI", targetDate: day(18))!
        let roadmap = store.roadmap(of: pid, today: t0)!
        XCTAssertEqual(roadmap.upcoming.map(\.id), [early, mid, late])
        XCTAssertEqual(roadmap.nextUp?.id, early)
        store.moveMilestoneDate(late, in: pid, to: day(1))
        XCTAssertEqual(store.roadmap(of: pid, today: t0)!.upcoming.map(\.id), [late, early, mid], "a new date re-sorts it")
    }

    func testEachMilestoneGetsItsOwnColor() async {
        let (store, pid) = await makeStore()
        let ids = (1...4).map { store.addMilestone(to: pid, title: "M\($0)", targetDate: day($0 * 7))! }
        let colors = ids.compactMap { store.milestone($0, in: pid)?.colorHex }
        XCTAssertEqual(colors.count, 4)
        XCTAssertEqual(Set(colors).count, 4, "neighbors never share a color")
        let picked = store.addMilestone(to: pid, title: "Pink", targetDate: day(3), colorHex: 0xD6457E)!
        XCTAssertEqual(store.milestone(picked, in: pid)?.colorHex, 0xD6457E)
    }

    func testReachAndReopen() async {
        let (store, pid) = await makeStore()
        let a = store.addMilestone(to: pid, title: "A", targetDate: day(2))!
        let b = store.addMilestone(to: pid, title: "B", targetDate: day(9))!
        store.reachMilestone(a, in: pid, now: t0)
        var roadmap = store.roadmap(of: pid, today: t0)!
        XCTAssertEqual(roadmap.reached.map(\.id), [a])
        XCTAssertEqual(roadmap.nextUp?.id, b, "the next date takes over")
        store.reopenMilestone(a, in: pid)
        roadmap = store.roadmap(of: pid, today: t0)!
        XCTAssertEqual(roadmap.upcoming.map(\.id), [a, b], "back on its date")
    }

    func testOldStagesDecodeAndUndatedAskForADate() throws {
        let id = UUID()
        let json = """
        {"id":"\(id.uuidString)","title":"Switch traffic","doneWhen":"","stage":"later","createdAt":"2026-12-12T08:05:58.585Z"}
        """
        let m = try LocalJSONWorkspaceRepository.makeDecoder().decode(Milestone.self, from: Data(json.utf8))
        XCTAssertNil(m.targetDate)
        let encoded = String(data: try LocalJSONWorkspaceRepository.makeEncoder().encode(m), encoding: .utf8)!
        XCTAssertFalse(encoded.contains("stage"), "stages are gone")
        let project = Project(name: "P", colorHex: 1, milestones: [m])
        XCTAssertNotNil(project.milestones[0].colorHex, "normalized gives it a color")
    }

    func testUndatedMilestoneGetsADate() async {
        let (store, pid) = await makeStore()
        let id = store.addMilestone(to: pid, title: "Old", targetDate: nil)!
        XCTAssertEqual(store.roadmap(of: pid)!.undated.map(\.id), [id])
        store.updateMilestone(id, in: pid, targetDate: day(4))
        XCTAssertEqual(store.roadmap(of: pid)!.upcoming.map(\.id), [id])
        XCTAssertTrue(store.roadmap(of: pid)!.undated.isEmpty)
    }

    func testProgressCountsTasks() async {
        let (store, pid) = await makeStore()
        let m = store.addMilestone(to: pid, title: "A", targetDate: t0)!
        let t1 = store.addTask(title: "one", projectId: pid)!
        let t2 = store.addTask(title: "two", projectId: pid)!
        let t3 = store.addTask(title: "three", projectId: pid)!
        store.setMilestone([t1, t2, t3], m)
        store.setStatus(t1, .done)
        let now = store.roadmap(of: pid)!.nextUp!
        XCTAssertEqual(now.done, 1)
        XCTAssertEqual(now.total, 3)
        _ = t3
    }

    func testDeletingMilestoneUnlinksTasks() async {
        let (store, pid) = await makeStore()
        let m = store.addMilestone(to: pid, title: "A", targetDate: t0)!
        let t = store.addTask(title: "one", projectId: pid)!
        store.setMilestone([t], m)
        XCTAssertEqual(store.task(t)?.milestoneId, m)
        store.deleteMilestone(m, in: pid)
        XCTAssertNil(store.task(t)?.milestoneId)
        _ = store.undo()
        XCTAssertEqual(store.task(t)?.milestoneId, m, "undo brings both back")
    }

    func testMovingTaskToAnotherProjectDropsMilestone() async {
        let (store, pid) = await makeStore()
        let other = store.addProject(name: "Other", now: t0)!
        let m = store.addMilestone(to: pid, title: "A", targetDate: t0)!
        let t = store.addTask(title: "one", projectId: pid)!
        store.setMilestone([t], m)
        store.setProject(t, other)
        XCTAssertNil(store.task(t)?.milestoneId)
        // A milestone of another project can't be set
        let t2 = store.addTask(title: "two", projectId: other)!
        store.setMilestone([t2], m)
        XCTAssertNil(store.task(t2)?.milestoneId)
    }

    func testBringInTasksByLabel() async {
        let (store, pid) = await makeStore()
        let labelId = store.addLabel("phase-2")!
        let t1 = store.addTask(title: "one", projectId: pid)!
        let t2 = store.addTask(title: "two", projectId: pid)!
        store.setLabels(t1, [labelId])
        let m = store.addMilestone(to: pid, title: "Phase 2", targetDate: t0, labelId: labelId)!
        XCTAssertEqual(store.task(t1)?.milestoneId, m)
        XCTAssertNil(store.task(t2)?.milestoneId)
    }

    func testHealth() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let today = cal.date(from: DateComponents(year: 2026, month: 12, day: 11))!
        let day = { (n: Int) in cal.date(byAdding: .day, value: n, to: today)! }
        let m = { (d: Date?) in Milestone(title: "m", targetDate: d) }
        XCTAssertEqual(MilestoneRules.health(m(day(-1)), done: 9, total: 9, today: today, calendar: cal), .overdue)
        XCTAssertEqual(MilestoneRules.health(m(day(3)), done: 1, total: 4, today: today, calendar: cal), .atRisk)
        XCTAssertEqual(MilestoneRules.health(m(day(3)), done: 3, total: 4, today: today, calendar: cal), .onTrack)
        XCTAssertEqual(MilestoneRules.health(m(day(30)), done: 0, total: 4, today: today, calendar: cal), .onTrack)
        XCTAssertEqual(MilestoneRules.health(m(nil), done: 0, total: 0, today: today, calendar: cal), .undated)
    }

    func testRoundTripAndOldFiles() throws {
        let pid = UUID()
        let mid = UUID()
        var project = Project(id: pid, name: "P", colorHex: 0xFF6B4A)
        project.milestones = [Milestone(id: mid, title: "A", doneWhen: "done", targetDate: t0, colorHex: 0x2F6FDB, createdAt: t0)]
        let ws = Workspace(projects: [project], tasks: [TaskItem(projectId: pid, title: "t", milestoneId: mid)])
        let data = try LocalJSONWorkspaceRepository.makeEncoder().encode(ws)
        let back = try LocalJSONWorkspaceRepository.makeDecoder().decode(Workspace.self, from: data).migrated()
        XCTAssertEqual(back.projects[0].milestones, project.milestones)
        XCTAssertEqual(back.tasks[0].milestoneId, mid)

        // Schema 14 file with a dangling milestoneId from the removed milestone system
        let json = """
        {"schemaVersion":14,"projects":[{"id":"\(pid.uuidString)","name":"P","colorHex":1}],
         "tasks":[{"id":"\(UUID().uuidString)","projectId":"\(pid.uuidString)","title":"t","milestoneId":"\(UUID().uuidString)"}],
         "runningTimers":{},"timeEntries":[]}
        """
        let old = try LocalJSONWorkspaceRepository.makeDecoder().decode(Workspace.self, from: Data(json.utf8)).migrated()
        XCTAssertEqual(old.schemaVersion, 15)
        XCTAssertTrue(old.projects[0].milestones.isEmpty)
        XCTAssertNil(old.tasks[0].milestoneId)
    }
}

@MainActor
final class RoadmapDragTests: XCTestCase {
    private func makeStore() async -> (TaskStore, UUID) {
        let store = TaskStore(repository: InMemoryWorkspaceRepository(.empty), saveDelay: 0.05)
        await store.load()
        return (store, store.addProject(name: "P")!)
    }

    func testTimelineDateMove() async {
        let (store, pid) = await makeStore()
        let a = store.addMilestone(to: pid, title: "A", targetDate: Date())!
        let reached = store.addMilestone(to: pid, title: "R", targetDate: Date())!
        store.reachMilestone(reached, in: pid)
        let day = Date().addingTimeInterval(10 * 86_400)
        store.moveMilestoneDate(a, in: pid, to: day)
        XCTAssertEqual(store.milestone(a, in: pid)?.targetDate, Calendar.current.startOfDay(for: day))
        store.moveMilestoneDate(reached, in: pid, to: day)
        XCTAssertEqual(store.milestone(reached, in: pid)?.targetDate, Calendar.current.startOfDay(for: Date()), "reached ones stay put")
    }
}

@MainActor
final class PrinciplesTests: XCTestCase {
    func testPrinciplesSaveRoundTripAndUndo() async throws {
        let store = TaskStore(repository: InMemoryWorkspaceRepository(.empty), saveDelay: 0.05)
        await store.load()
        store.setPrinciples("- **Ship small**")
        XCTAssertEqual(store.workspace.principles, "- **Ship small**")
        let data = try JSONEncoder().encode(store.workspace)
        XCTAssertEqual(try JSONDecoder().decode(Workspace.self, from: data).principles, "- **Ship small**")
        _ = store.undo()
        XCTAssertEqual(store.workspace.principles, "")
        XCTAssertEqual(TasksViewModel.tabs(in: .all).last, .principles)
    }
}
