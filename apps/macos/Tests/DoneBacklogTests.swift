import XCTest
@testable import FlowMate

/// Done tasks never sit in the backlog: completing a sprint closes them with it, and ones left
/// there by older builds move to the past sprint they were finished in when the data loads.
@MainActor
final class DoneBacklogTests: XCTestCase {
    private let calendar = Calendar.current
    private lazy var now: Date = calendar.date(from: DateComponents(year: 2026, month: 10, day: 28, hour: 12))!

    private func makeStore() async -> (TaskStore, UUID) {
        let store = TaskStore(repository: InMemoryWorkspaceRepository(.empty), saveDelay: 0.05)
        await store.load()
        store.setSprintStart(date: now)
        let pid = store.addProject(name: "Atlas", now: now)!
        return (store, pid)
    }

    func testCompletingSprintClosesDoneBacklogTasks() async {
        let (store, pid) = await makeStore()
        let done = store.addTask(title: "Done in backlog", projectId: pid, sprintSlot: .backlog, now: now)!
        let open = store.addTask(title: "Open in backlog", projectId: pid, sprintSlot: .backlog, now: now)!
        let ahead = store.addTask(title: "Done ahead", projectId: pid, sprintSlot: .next, now: now)!
        _ = store.toggleDone([done, ahead], now: now.addingTimeInterval(3600))
        XCTAssertTrue(store.task(done)!.isDone)

        store.completeSprint(now: now.addingTimeInterval(86_400))

        XCTAssertEqual(store.task(done)?.sprintSlot, .closed)
        XCTAssertEqual(store.task(done)?.closedSprintNumber, 1)
        XCTAssertEqual(store.task(ahead)?.sprintSlot, .closed, "done ahead of time doesn't become active")
        XCTAssertEqual(store.task(open)?.sprintSlot, .backlog, "open backlog work stays")
        XCTAssertFalse(store.sprintTasks(slot: .backlog).contains { $0.id == done })
        let past = store.workspace.pastSprints.last!
        XCTAssertTrue(past.doneTaskIds.contains(done), "finished during the sprint, it counts toward it")
        XCTAssertTrue(past.doneTaskIds.contains(ahead))
    }

    func testDoneBacklogTaskFromAnOlderSprintMovesOutOnLoad() async {
        let (store, pid) = await makeStore()
        let id = store.addTask(title: "Old done", projectId: pid, sprintSlot: .backlog, now: now)!
        _ = store.toggleDone([id], now: now.addingTimeInterval(3600))
        var ws = store.workspace
        // As an older build left it: done long ago, still in the backlog after sprints moved on
        ws.pastSprints = [PastSprint(number: 1, startDate: now, endDate: now.addingTimeInterval(14 * 86_400),
                                     completedAt: now.addingTimeInterval(14 * 86_400))]
        ws.sprint.number = 2
        ws.sprint.startDate = now.addingTimeInterval(40 * 86_400)
        let migrated = ws.migrated(now: now.addingTimeInterval(41 * 86_400))
        let task = migrated.tasks.first { $0.id == id }!
        XCTAssertEqual(task.sprintSlot, .closed)
        XCTAssertEqual(task.closedSprintNumber, 1)
    }

    func testDoneInCurrentSprintStaysUntilSprintCompletes() async {
        let (store, pid) = await makeStore()
        let id = store.addTask(title: "Just done", projectId: pid, sprintSlot: .backlog, now: now)!
        _ = store.toggleDone([id], now: now.addingTimeInterval(3600))
        let migrated = store.workspace.migrated(now: now.addingTimeInterval(7200))
        XCTAssertEqual(migrated.tasks.first { $0.id == id }?.sprintSlot, .backlog)
    }
}
