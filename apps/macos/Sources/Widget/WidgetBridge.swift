import AppKit
import Combine
import Foundation
import WidgetKit

// The app's side of the desktop widget (the widget itself is in Widget/, the files they share in
// Sources/Shared/WidgetSnapshot.swift):
// - writes the widget's snapshot whenever what it shows changes (local edits, cloud sync, a new day)
//   and asks WidgetKit to redraw;
// - applies the widget's start / pause clicks to the timers through TaskStore, the same calls the
//   menu bar makes, so saving and cloud sync work exactly as for a click in the app.

extension TaskStore {
    /// What the widget shows: the menu bar's Today focus, with running clocks as start dates.
    func widgetSnapshot(now: Date = Date(), calendar: Calendar = .current) -> WidgetSnapshot {
        let today = Self.dayInterval(now, calendar: calendar)
        let listed = menuInProgressTasks(now: now)
        let running = listed.running.map { widgetTask($0, now: now, calendar: calendar) }
        // Today's logged time without the running sessions (the widget adds those from their start
        // dates). Summed from the entries alone, never "total minus running": that subtraction
        // differs in the last bits from one minute to the next, so equal data would give unequal
        // snapshots and reload the widget on every edit while a timer runs.
        let logged = trackedSpans(now: now).filter { !$0.isRunning }.reduce(0.0) { $0 + $1.seconds(in: today) }
        return WidgetSnapshot(
            day: today.start,
            trackedTodayBaseSeconds: logged,
            summaryTail: menuTodaySummaryTail(now: now),
            hasProjects: !projects.isEmpty,
            running: running,
            focus: listed.paused.map { widgetTask($0, now: now, calendar: calendar) }
        )
    }

    private func widgetTask(_ task: TaskItem, now: Date, calendar: Calendar) -> WidgetSnapshot.Task {
        let project = project(of: task).map { project -> WidgetSnapshot.Project in
            var shared = WidgetSnapshot.Project(name: project.name, colorHex: project.colorHex)
            switch project.icon {
            case let .emoji(emoji)?: shared.emoji = emoji
            case let .symbol(symbol)?: shared.symbol = symbol
            // An uploaded picture lives in the app's folder; the widget shows the letter
            case .image?, nil: break
            }
            return shared
        }
        let reason = widgetReason(task, now: now, calendar: calendar)
        return WidgetSnapshot.Task(
            id: task.id,
            title: task.title,
            project: project,
            expectedMinutes: task.expectedMinutes,
            spentSeconds: task.spentSeconds,
            runningSince: startedAt(task.id),
            reason: reason?.text,
            risk: reason?.risk ?? false
        )
    }

    /// Why a task is in Today focus: "Overdue · Nov 28", "Due today", "From yesterday", "Today",
    /// "In progress".
    private func widgetReason(_ task: TaskItem, now: Date, calendar: Calendar) -> (text: String, risk: Bool)? {
        if isOverdue(task, now: now), let due = task.dueDate { return ("Overdue · " + TaskDates.dueLabel(due, now: now), true) }
        if isDueToday(task, now: now) { return ("Due today", true) }
        if isInFocus(task, now: now, calendar: calendar) { return (focusCarryLabel(task, now: now, calendar: calendar) ?? "Today", false) }
        if task.statusCategory == .started { return ("In progress", false) }
        return nil
    }

    /// Applies one widget click. Returns false when it has to wait (the workspace isn't loaded or
    /// can't be saved yet); the command stays queued.
    func applyWidgetCommand(_ command: WidgetCommand, now: Date = Date()) -> Bool {
        guard isLoaded, !savesBlocked else { return false }
        // The click's own time, never in the future, and a pause never before its timer started
        let date = min(command.date, now)
        switch command.action {
        case .start:
            guard let id = command.taskId, task(id) != nil, !isRunning(id) else { return true }
            startTimer(id, now: date)
        case .pause:
            guard let id = command.taskId, let since = startedAt(id) else { return true }
            pauseTimer(id, now: max(date, since))
        case .pauseAll:
            for (id, since) in workspace.runningTimers {
                pauseTimer(id, now: max(date, since))
            }
        }
        return true
    }
}

@MainActor
final class WidgetBridge {
    static let shared = WidgetBridge()

    private(set) var store: TaskStore?
    private(set) var folder: WidgetSharedFolder?
    private var cancellables: Set<AnyCancellable> = []
    private var lastWritten: WidgetSnapshot?
    private var commandsWatcher: DispatchSourceFileSystemObject?
    /// Asks WidgetKit to redraw the widget (tests count the calls instead)
    var reloadWidget: () -> Void = { WidgetCenter.shared.reloadTimelines(ofKind: WidgetSharedFolder.widgetKind) }

    /// Starts when this build has the widget (an App Group in Info.plist); otherwise does nothing.
    func start(store: TaskStore) {
        guard self.store == nil, let folder = WidgetSharedFolder.current else { return }
        attach(store: store, folder: folder)
        // Anything the widget shows: the workspace (local edits and cloud sync both set it),
        // the day (midnight, wake) and the first load
        store.$workspace.map { _ in () }
            .merge(with: store.$currentDay.map { _ in () }, store.$isLoaded.map { _ in () })
            // DispatchQueue, not RunLoop.main: a run loop scheduler waits while a menu is open
            // or a window is being resized
            .debounce(for: .milliseconds(300), scheduler: DispatchQueue.main)
            .sink { [weak self] in
                self?.applyCommands()
                self?.writeSnapshot()
            }
            .store(in: &cancellables)
        watchCommands()
    }

    /// The store and folder to work with, without observing anything (start does that; tests
    /// call writeSnapshot and applyCommands themselves)
    func attach(store: TaskStore, folder: WidgetSharedFolder) {
        self.store = store
        self.folder = folder
    }

    /// Writes the snapshot when it differs from the last one and asks the widget to redraw.
    /// Clocks ticking don't change it, so this runs only on real changes (widget reloads are rationed).
    func writeSnapshot() {
        // An unreadable workspace loads empty: the widget would say there's nothing to do
        guard let store, let folder, store.isLoaded, !store.savesBlocked else { return }
        let snapshot = store.widgetSnapshot()
        guard snapshot != lastWritten || folder.readSnapshot() != snapshot else { return }
        do {
            try folder.writeSnapshot(snapshot)
            lastWritten = snapshot
            reloadWidget()
        } catch {
            Logger.shared.error("Couldn't write the widget snapshot", error: error)
        }
    }

    /// Applies the widget's waiting clicks, oldest first.
    func applyCommands() {
        guard let store, let folder else { return }
        for pending in folder.pendingCommands() {
            if let command = pending.command, !store.applyWidgetCommand(command) { return }
            // Applied, or unreadable: either way it's done
            try? FileManager.default.removeItem(at: pending.file)
        }
    }

    /// Wakes on new files in the commands folder.
    private func watchCommands() {
        guard let folder else { return }
        try? FileManager.default.createDirectory(at: folder.commandsURL, withIntermediateDirectories: true)
        let descriptor = Darwin.open(folder.commandsURL.path, O_EVTONLY)
        guard descriptor >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: .write, queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                self?.applyCommands()
                self?.writeSnapshot()
                // The widget patches the snapshot itself on a click; if its write lands after ours
                // (or the click changed nothing here), the next look puts the real one back
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self?.writeSnapshot() }
            }
        }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        commandsWatcher = source
    }

    private var pendingLink: AnyCancellable?

    /// Opens a widget link: <scheme>://task/<id> or <scheme>://today. A link that launched the app
    /// waits for the workspace to load, else the task isn't found yet.
    func open(_ url: URL) -> Bool {
        guard url.scheme == WidgetSharedFolder.urlScheme, let link = WidgetLink(url: url) else { return false }
        pendingLink = (store ?? TaskStore.shared).$isLoaded
            .first(where: { $0 })
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                MainActor.assumeIsolated {
                    switch link {
                    case let .task(id): MenuNavigation.openTask(id)
                    case .today: MenuNavigation.openToday()
                    }
                    self?.pendingLink = nil
                }
            }
        return true
    }
}
