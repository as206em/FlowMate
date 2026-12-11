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

    func testOneNowPerProject() async {
        let (store, pid) = await makeStore()
        let a = store.addMilestone(to: pid, title: "Checkout v2", stage: .now)!
        let b = store.addMilestone(to: pid, title: "Wholesale", stage: .next)!
        let c = store.addMilestone(to: pid, title: "Storefront", stage: .now)!
        let roadmap = store.roadmap(of: pid)!
        XCTAssertEqual(roadmap.now?.id, c, "the new Now takes over")
        XCTAssertEqual(roadmap.next.map(\.id), [a, b], "the old Now goes to the front of Next")
    }

    func testReachingNowPromotesFirstNext() async {
        let (store, pid) = await makeStore()
        let a = store.addMilestone(to: pid, title: "A", stage: .now)!
        let b = store.addMilestone(to: pid, title: "B")!
        _ = store.addMilestone(to: pid, title: "C")!
        store.reachMilestone(a, in: pid, now: t0)
        let roadmap = store.roadmap(of: pid)!
        XCTAssertEqual(roadmap.reached.map(\.id), [a])
        XCTAssertEqual(roadmap.now?.id, b)
        XCTAssertEqual(roadmap.next.count, 1)
        store.reopenMilestone(a, in: pid)
        XCTAssertEqual(store.roadmap(of: pid)!.now?.id, b, "reopened goes to Next while there is a Now")
        XCTAssertTrue(store.roadmap(of: pid)!.next.contains { $0.id == a })
    }

    func testLaterHasNoDate() async {
        let (store, pid) = await makeStore()
        let id = store.addMilestone(to: pid, title: "Loyalty", stage: .next, targetDate: t0)!
        XCTAssertNotNil(store.milestone(id, in: pid)?.targetDate)
        store.setMilestoneStage(id, in: pid, .later)
        XCTAssertNil(store.milestone(id, in: pid)?.targetDate)
        XCTAssertNil(Milestone(title: "x", targetDate: t0, stage: .later).targetDate)
    }

    func testProgressCountsTasks() async {
        let (store, pid) = await makeStore()
        let m = store.addMilestone(to: pid, title: "A", stage: .now)!
        let t1 = store.addTask(title: "one", projectId: pid)!
        let t2 = store.addTask(title: "two", projectId: pid)!
        let t3 = store.addTask(title: "three", projectId: pid)!
        store.setMilestone([t1, t2, t3], m)
        store.setStatus(t1, .done)
        let now = store.roadmap(of: pid)!.now!
        XCTAssertEqual(now.done, 1)
        XCTAssertEqual(now.total, 3)
        _ = t3
    }

    func testDeletingMilestoneUnlinksTasks() async {
        let (store, pid) = await makeStore()
        let m = store.addMilestone(to: pid, title: "A")!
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
        let m = store.addMilestone(to: pid, title: "A")!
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
        let m = store.addMilestone(to: pid, title: "Phase 2", labelId: labelId)!
        XCTAssertEqual(store.task(t1)?.milestoneId, m)
        XCTAssertNil(store.task(t2)?.milestoneId)
    }

    func testHealth() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let today = cal.date(from: DateComponents(year: 2026, month: 12, day: 11))!
        let day = { (n: Int) in cal.date(byAdding: .day, value: n, to: today)! }
        let m = { (d: Date?) in Milestone(title: "m", targetDate: d, stage: .now) }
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
        project.milestones = [Milestone(id: mid, title: "A", doneWhen: "done", stage: .now, createdAt: t0)]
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

    func testPlaceReordersAndChangesStage() async {
        let (store, pid) = await makeStore()
        let now = store.addMilestone(to: pid, title: "Now", stage: .now)!
        let a = store.addMilestone(to: pid, title: "A")!
        let b = store.addMilestone(to: pid, title: "B")!
        let c = store.addMilestone(to: pid, title: "C", stage: .later)!
        store.placeMilestone(b, in: pid, stage: .next, before: a)
        XCTAssertEqual(store.roadmap(of: pid)!.next.map(\.id), [b, a])
        store.placeMilestone(c, in: pid, stage: .now)
        let r = store.roadmap(of: pid)!
        XCTAssertEqual(r.now?.id, c)
        XCTAssertEqual(r.next.map(\.id), [now, b, a], "old Now goes to the front of Next")
        store.placeMilestone(a, in: pid, stage: .later)
        XCTAssertEqual(store.roadmap(of: pid)!.later.map(\.id), [a])
        _ = store.undo()
        XCTAssertEqual(store.roadmap(of: pid)!.next.map(\.id), [now, b, a])
    }

    func testTimelineDateMove() async {
        let (store, pid) = await makeStore()
        let a = store.addMilestone(to: pid, title: "A", stage: .next, targetDate: Date())!
        let later = store.addMilestone(to: pid, title: "L", stage: .later)!
        let day = Date().addingTimeInterval(10 * 86_400)
        store.moveMilestoneDate(a, in: pid, to: day)
        XCTAssertEqual(store.milestone(a, in: pid)?.targetDate, Calendar.current.startOfDay(for: day))
        store.moveMilestoneDate(later, in: pid, to: day)
        XCTAssertNil(store.milestone(later, in: pid)?.targetDate)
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
