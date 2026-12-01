import XCTest
@testable import FlowMate

/// The desktop widget's data: the snapshot the app writes (WidgetSnapshot, TaskStore.widgetSnapshot)
/// and the clicks it sends back (WidgetCommand, TaskStore.applyWidgetCommand).
@MainActor
final class WidgetBridgeTests: XCTestCase {
    private let calendar = Calendar.current
    /// Fri Oct 30 2026, 12:00 local time
    private lazy var now: Date = calendar.date(from: DateComponents(year: 2026, month: 10, day: 30, hour: 12))!
    private var today: Date { calendar.startOfDay(for: now) }
    private func day(_ offset: Int) -> Date { calendar.date(byAdding: .day, value: offset, to: today)! }

    private func makeStore() async -> (TaskStore, UUID) {
        let store = TaskStore(repository: InMemoryWorkspaceRepository(.empty), saveDelay: 0.05)
        await store.load()
        let project = store.addProject(name: "Liloxi", now: now)!
        store.clearUndoHistory()
        return (store, project)
    }

    // MARK: - Snapshot

    /// The widget lists what the menu lists, in the menu's order, with the menu's summary line.
    func testSnapshotMirrorsTheMenu() async {
        let (store, project) = await makeStore()
        let overdue = store.addTask(title: "Overdue", projectId: project, now: now)!
        store.setDueDate(overdue, day(-2))
        let due = store.addTask(title: "Due today", projectId: project, now: now)!
        store.setDueDate(due, day(0))
        let pinned = store.addTask(title: "Pinned", projectId: project, now: now)!
        store.addToToday([pinned], now: now)
        let running = store.addTask(title: "Running", projectId: project, now: now)!
        store.startTimer(running, now: now.addingTimeInterval(-30 * 60))
        _ = store.addTask(title: "Not today", projectId: project, now: now)

        let snapshot = store.widgetSnapshot(now: now, calendar: calendar)
        let menu = store.menuInProgressTasks(now: now)
        XCTAssertEqual(snapshot.running.map(\.id), menu.running.map(\.id))
        XCTAssertEqual(snapshot.focus.map(\.id), menu.paused.map(\.id))
        XCTAssertEqual(snapshot.running.first?.runningSince, now.addingTimeInterval(-30 * 60))
        XCTAssertEqual(snapshot.summary(at: now), store.menuTodaySummary(now: now))
        XCTAssertEqual(snapshot.day, today)
        XCTAssertTrue(snapshot.hasProjects)
        XCTAssertEqual(snapshot.running.first?.project?.name, "Liloxi")

        let reasons = Dictionary(uniqueKeysWithValues: snapshot.focus.map { ($0.id, $0) })
        XCTAssertEqual(reasons[overdue]?.reason, "Overdue · " + TaskDates.dueLabel(day(-2), now: now))
        XCTAssertEqual(reasons[overdue]?.risk, true)
        XCTAssertEqual(reasons[due]?.reason, "Due today")
        XCTAssertEqual(reasons[due]?.risk, true)
        XCTAssertEqual(reasons[pinned]?.reason, "Today")
        XCTAssertEqual(reasons[pinned]?.risk, false)
    }

    /// Running clocks and today's total move on in the widget without a new snapshot, matching
    /// what the menu shows at that minute.
    func testSnapshotClocksMoveWithTime() async {
        let (store, project) = await makeStore()
        let task = store.addTask(title: "Running", projectId: project, now: now)!
        store.startTimer(task, now: now.addingTimeInterval(-10 * 60))
        let snapshot = store.widgetSnapshot(now: now, calendar: calendar)
        let later = now.addingTimeInterval(47 * 60)
        XCTAssertEqual(snapshot.summary(at: later), store.menuTodaySummary(now: later))
        XCTAssertEqual(snapshot.running.first?.elapsedSeconds(at: later) ?? 0, store.elapsed(task, now: later), accuracy: 0.5)
        XCTAssertEqual(WidgetSnapshot.clock(seconds: 57 * 60), "0:57")
    }

    /// A timer started yesterday counts only today's part in today's total.
    func testTimerFromYesterdayCountsTodayOnly() async {
        let (store, project) = await makeStore()
        let task = store.addTask(title: "Overnight", projectId: project, now: now)!
        store.startTimer(task, now: today.addingTimeInterval(-60 * 60))
        let snapshot = store.widgetSnapshot(now: now, calendar: calendar)
        XCTAssertEqual(snapshot.trackedTodaySeconds(at: now), store.trackedToday(now: now, calendar: calendar), accuracy: 0.5)
    }

    /// The same data gives an equal snapshot, so the app doesn't rewrite it (or reload the widget)
    /// when nothing the widget shows changed.
    func testSnapshotIsStableWithoutChanges() async {
        let (store, project) = await makeStore()
        let task = store.addTask(title: "Running", projectId: project, now: now)!
        store.startTimer(task, now: now)
        XCTAssertEqual(store.widgetSnapshot(now: now, calendar: calendar),
                       store.widgetSnapshot(now: now.addingTimeInterval(20 * 60), calendar: calendar))
    }

    /// Fractional logged time plus a running timer: still equal snapshots minute after minute
    /// ("total minus running" drifted in the last bits and reloaded the widget on every edit).
    func testSnapshotIsStableWithFractionalTime() async {
        let (store, project) = await makeStore()
        let logged = store.addTask(title: "Logged", projectId: project, now: now)!
        store.addTimeEntry(taskId: logged, start: today.addingTimeInterval(3600.123_456), end: today.addingTimeInterval(9_123.987_654), now: now)
        let running = store.addTask(title: "Running", projectId: project, now: now)!
        store.startTimer(running, now: now.addingTimeInterval(-777.777))
        let first = store.widgetSnapshot(now: now, calendar: calendar)
        for minute in 1...120 {
            let later = now.addingTimeInterval(Double(minute) * 60 + 0.333 * Double(minute))
            XCTAssertEqual(store.widgetSnapshot(now: later, calendar: calendar), first, "minute \(minute)")
        }
        XCTAssertEqual(first.trackedTodaySeconds(at: now), store.trackedToday(now: now, calendar: calendar), accuracy: 0.001)
    }

    /// Past midnight a snapshot the app hasn't replaced shows only the running time since
    /// midnight, without yesterday's total or counts.
    func testStaleSnapshotAfterMidnight() async {
        let (store, project) = await makeStore()
        let logged = store.addTask(title: "Logged", projectId: project, now: now)!
        store.addTimeEntry(taskId: logged, start: today.addingTimeInterval(3600), end: today.addingTimeInterval(5 * 3600), now: now)
        let due = store.addTask(title: "Due", projectId: project, now: now)!
        store.setDueDate(due, day(0))
        let running = store.addTask(title: "Running", projectId: project, now: now)!
        store.startTimer(running, now: day(1).addingTimeInterval(-3600))
        let snapshot = store.widgetSnapshot(now: day(1).addingTimeInterval(-60), calendar: calendar)
        XCTAssertTrue(snapshot.summary(at: day(1).addingTimeInterval(-60), calendar: calendar).hasSuffix("1 due"))

        let morning = day(1).addingTimeInterval(9 * 3600)
        XCTAssertFalse(snapshot.isCurrent(at: morning, calendar: calendar))
        XCTAssertEqual(snapshot.trackedTodaySeconds(at: morning, calendar: calendar), 9 * 3600, accuracy: 0.5)
        XCTAssertEqual(snapshot.summary(at: morning, calendar: calendar), "Today 9h")
    }

    func testSnapshotFileRoundTrip() async throws {
        let (store, project) = await makeStore()
        let task = store.addTask(title: "Running", projectId: project, now: now)!
        store.startTimer(task, now: now)
        let folder = WidgetSharedFolder(url: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: folder.url) }
        let snapshot = store.widgetSnapshot(now: now, calendar: calendar)
        try folder.writeSnapshot(snapshot)
        XCTAssertEqual(folder.readSnapshot(), snapshot)
    }

    // MARK: - Commands

    func testCommandsQueueInClickOrder() throws {
        let folder = WidgetSharedFolder(url: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: folder.url) }
        let id = UUID()
        try folder.send(WidgetCommand(action: .pause, taskId: id, date: now.addingTimeInterval(5)))
        try folder.send(WidgetCommand(action: .start, taskId: id, date: now))
        XCTAssertEqual(folder.pendingCommands().compactMap(\.command?.action), [.start, .pause])
    }

    /// A click starts and pauses the real timer at the click's time, through the same calls as
    /// the menu (so the change saves and syncs like any other).
    func testStartAndPauseCommands() async {
        let (store, project) = await makeStore()
        let task = store.addTask(title: "Task", projectId: project, now: now)!
        XCTAssertTrue(store.applyWidgetCommand(WidgetCommand(action: .start, taskId: task, date: now), now: now))
        XCTAssertEqual(store.startedAt(task), now)
        // Applied twice (or late): no second start
        XCTAssertTrue(store.applyWidgetCommand(WidgetCommand(action: .start, taskId: task, date: now.addingTimeInterval(60)), now: now))
        XCTAssertEqual(store.startedAt(task), now)

        let pausedAt = now.addingTimeInterval(25 * 60)
        XCTAssertTrue(store.applyWidgetCommand(WidgetCommand(action: .pause, taskId: task, date: pausedAt), now: pausedAt.addingTimeInterval(120)))
        XCTAssertFalse(store.isRunning(task))
        XCTAssertEqual(store.task(task)?.spentSeconds ?? 0, 25 * 60, accuracy: 0.5)
        XCTAssertTrue(store.hasUnsavedChanges)
    }

    /// A click queued while the app was closed keeps its time; a future date is clamped to now.
    func testCommandTimesAreClamped() async {
        let (store, project) = await makeStore()
        let task = store.addTask(title: "Task", projectId: project, now: now)!
        XCTAssertTrue(store.applyWidgetCommand(WidgetCommand(action: .start, taskId: task, date: now.addingTimeInterval(600)), now: now))
        XCTAssertEqual(store.startedAt(task), now)
        // A pause dated before the start never makes negative time
        XCTAssertTrue(store.applyWidgetCommand(WidgetCommand(action: .pause, taskId: task, date: now.addingTimeInterval(-600)), now: now.addingTimeInterval(60)))
        XCTAssertEqual(store.task(task)?.spentSeconds ?? -1, 0, accuracy: 0.5)
    }

    func testPauseAllAndUnknownTasks() async {
        let (store, project) = await makeStore()
        let a = store.addTask(title: "A", projectId: project, now: now)!
        let b = store.addTask(title: "B", projectId: project, now: now)!
        store.startTimer(a, now: now)
        store.startTimer(b, now: now)
        XCTAssertTrue(store.applyWidgetCommand(WidgetCommand(action: .pauseAll, taskId: nil, date: now.addingTimeInterval(60)), now: now.addingTimeInterval(60)))
        XCTAssertFalse(store.hasRunningTimers)
        // A task deleted since the click: nothing happens, the command is done
        XCTAssertTrue(store.applyWidgetCommand(WidgetCommand(action: .start, taskId: UUID(), date: now), now: now))
        XCTAssertFalse(store.hasRunningTimers)
    }

    /// Before the workspace loads a click waits (applying it to the empty store would lose it).
    func testCommandsWaitForTheLoad() {
        let store = TaskStore(repository: InMemoryWorkspaceRepository(.empty), saveDelay: 0.05)
        XCTAssertFalse(store.applyWidgetCommand(WidgetCommand(action: .pauseAll, taskId: nil, date: now), now: now))
    }

    // MARK: - Bridge (files)

    private func tempFolder() -> WidgetSharedFolder {
        WidgetSharedFolder(url: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
    }

    /// A click made before the workspace loads waits in the folder; once loaded it's applied and
    /// removed. An unreadable command file is removed too.
    func testBridgeAppliesCommandsOnceLoaded() async throws {
        let folder = tempFolder()
        defer { try? FileManager.default.removeItem(at: folder.url) }
        let store = TaskStore(repository: InMemoryWorkspaceRepository(.empty), saveDelay: 0.05)
        let bridge = WidgetBridge()
        bridge.attach(store: store, folder: folder)
        try folder.send(WidgetCommand(action: .pauseAll, taskId: nil, date: Date()))
        try Data("not json".utf8).write(to: folder.commandsURL.appendingPathComponent("0-broken.json"))

        bridge.applyCommands()
        XCTAssertEqual(folder.pendingCommands().map(\.command?.action), [.pauseAll], "the broken file is dropped, the click waits for the load")

        await store.load()
        let project = store.addProject(name: "P", now: now)!
        let task = store.addTask(title: "T", projectId: project, now: now)!
        try folder.send(WidgetCommand(action: .start, taskId: task, date: Date()))
        bridge.applyCommands()
        XCTAssertTrue(folder.pendingCommands().isEmpty)
        XCTAssertTrue(store.isRunning(task), "the start after the pause-all ran, in order")
    }

    /// The snapshot is written (and the widget reloaded) only when it changes, and put back when
    /// a widget click patched the file with something the app didn't do.
    func testBridgeWritesOnlyChanges() async throws {
        let folder = tempFolder()
        defer { try? FileManager.default.removeItem(at: folder.url) }
        let (store, project) = await makeStore()
        let bridge = WidgetBridge()
        var reloads = 0
        bridge.reloadWidget = { reloads += 1 }
        bridge.attach(store: store, folder: folder)

        bridge.writeSnapshot()
        XCTAssertEqual(reloads, 1)
        XCTAssertNotNil(folder.readSnapshot())
        bridge.writeSnapshot()
        XCTAssertEqual(reloads, 1, "nothing changed")

        let task = store.addTask(title: "T", projectId: project, now: Date())!
        store.addToToday([task])
        bridge.writeSnapshot()
        XCTAssertEqual(reloads, 2)

        // The widget's guess (task running) the app never applied: the next write restores the truth
        var patched = folder.readSnapshot()!
        var guessed = patched.focus.removeFirst()
        guessed.runningSince = Date()
        patched.running.append(guessed)
        try folder.writeSnapshot(patched)
        bridge.writeSnapshot()
        XCTAssertEqual(reloads, 3)
        XCTAssertEqual(folder.readSnapshot()?.running.isEmpty, true)
    }

    // MARK: - Links

    func testLinks() {
        let id = UUID()
        let url = WidgetLink.task(id).url(scheme: "flowmate-dev")!
        XCTAssertEqual(url.absoluteString, "flowmate-dev://task/\(id.uuidString)")
        guard case let .task(parsed)? = WidgetLink(url: url) else { return XCTFail("not a task link") }
        XCTAssertEqual(parsed, id)
        guard case .today? = WidgetLink(url: WidgetLink.today.url(scheme: "flowmate-dev")!) else { return XCTFail("not today") }
        XCTAssertNil(WidgetLink(url: URL(string: "flowmate-dev://nope")!))
    }
}
