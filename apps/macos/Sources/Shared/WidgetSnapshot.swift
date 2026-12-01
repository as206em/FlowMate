import Foundation

// Shared by the app and the desktop widget (Widget/, built by Widget/build-widget.sh): the files
// they exchange through the App Group folder. Foundation only, nothing app-specific.
//
// - The app writes `widget-snapshot.json`: what the widget draws (Today focus, as in the menu bar).
// - A widget button writes a command into `widget-commands/`; the app applies it to its timers
//   (through TaskStore, like a click in the menu) and writes a fresh snapshot.
// The widget never reads or writes the workspace itself.

/// What the widget shows. Times that keep moving (running clocks, today's total) are stored as
/// start dates and base amounts so the widget works them out for any minute without the app.
struct WidgetSnapshot: Codable, Equatable {
    struct Project: Codable, Equatable {
        var name: String
        var colorHex: UInt32
        /// An emoji or an SF Symbol name, when the project has one (else its first letter)
        var emoji: String?
        var symbol: String?
    }

    struct Task: Codable, Equatable, Identifiable {
        var id: UUID
        var title: String
        var project: Project?
        var expectedMinutes: Int
        /// Time tracked before the current run
        var spentSeconds: Double
        /// When the running timer started; nil when it isn't running
        var runningSince: Date?
        /// Why it's in Today focus: "Overdue · Nov 28", "Due today", "From yesterday"…
        var reason: String?
        /// Overdue or due today (drawn in red)
        var risk: Bool

        var isRunning: Bool { runningSince != nil }

        func elapsedSeconds(at date: Date) -> Double {
            spentSeconds + (runningSince.map { max(0, date.timeIntervalSince($0)) } ?? 0)
        }
    }

    static let version = 1

    var version = WidgetSnapshot.version
    /// The day it was made for (start of day). Past midnight it's stale until the app writes again.
    var day: Date
    /// Time tracked today without the running sessions (they're added from their start dates)
    var trackedTodayBaseSeconds: Double
    /// What follows "Today 3h 20m" in the menu: " · 2 due · 1 overdue", " · 3 planned" or ""
    var summaryTail: String
    var hasProjects: Bool
    /// Running timers, earliest started first
    var running: [Task]
    /// The rest of Today focus in the menu's order (in progress, overdue, due today, pinned)
    var focus: [Task]

    /// Made for `date`'s day. Past midnight a snapshot is stale until the app writes again (it
    /// does on its day change, but not while it's quit).
    func isCurrent(at date: Date, calendar: Calendar = .current) -> Bool {
        calendar.isDate(day, inSameDayAs: date)
    }

    /// "Today 3h 20m · 2 due" at `date`. On a stale snapshot: only the running timers' time since
    /// midnight, without yesterday's counts.
    func summary(at date: Date, calendar: Calendar = .current) -> String {
        "Today " + Self.duration(minutes: Int(trackedTodaySeconds(at: date, calendar: calendar) / 60))
            + (isCurrent(at: date, calendar: calendar) ? summaryTail : "")
    }

    func trackedTodaySeconds(at date: Date, calendar: Calendar = .current) -> Double {
        let current = isCurrent(at: date, calendar: calendar)
        let dayStart = current ? day : calendar.startOfDay(for: date)
        return (current ? trackedTodayBaseSeconds : 0) + running.reduce(0) { total, task in
            guard let since = task.runningSince else { return total }
            return total + max(0, date.timeIntervalSince(max(since, dayStart)))
        }
    }

    /// 45m, 2h, 2h 30m (the app's Focus.durationString)
    static func duration(minutes: Int) -> String {
        let h = minutes / 60, m = minutes % 60
        if h == 0 { return "\(m)m" }
        return m == 0 ? "\(h)h" : "\(h)h \(m)m"
    }

    /// 0:47, 2:05 (the app's minute clock, Focus.clockString)
    static func clock(seconds: Double) -> String {
        let minutes = max(0, Int(seconds)) / 60
        return String(format: "%d:%02d", minutes / 60, minutes % 60)
    }
}

/// A click on a widget button, for the app to apply. Explicit start / pause (not "toggle"), with
/// the click's time, so a command applied late (the app wasn't running) or twice does the right thing.
struct WidgetCommand: Codable, Equatable {
    enum Action: String, Codable {
        case start, pause, pauseAll
    }

    var action: Action
    var taskId: UUID?
    var date: Date
}

/// The App Group folder the app and the widget share, and the files in it.
struct WidgetSharedFolder {
    /// Info.plist key holding the App Group id (set by build-app.sh; missing in builds without the widget)
    static let groupInfoKey = "FlowMateAppGroup"
    /// Info.plist key holding the link scheme that opens tasks ("flowmate", "flowmate-dev")
    static let schemeInfoKey = "FlowMateURLScheme"
    static let widgetKind = "FlowMateTodayFocus"

    let url: URL

    var snapshotURL: URL { url.appendingPathComponent("widget-snapshot.json") }
    var commandsURL: URL { url.appendingPathComponent("widget-commands", isDirectory: true) }

    /// This build's shared folder, or nil when it has none (no App Group in Info.plist)
    static var current: WidgetSharedFolder? {
        guard let group = Bundle.main.object(forInfoDictionaryKey: groupInfoKey) as? String, !group.isEmpty,
              let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)
        else { return nil }
        return WidgetSharedFolder(url: url)
    }

    static var urlScheme: String? {
        guard let scheme = Bundle.main.object(forInfoDictionaryKey: schemeInfoKey) as? String, !scheme.isEmpty else { return nil }
        return scheme
    }

    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()

    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }()

    // MARK: Snapshot

    func readSnapshot() -> WidgetSnapshot? {
        guard let data = try? Data(contentsOf: snapshotURL),
              let snapshot = try? Self.decoder.decode(WidgetSnapshot.self, from: data),
              snapshot.version == WidgetSnapshot.version
        else { return nil }
        return snapshot
    }

    /// The snapshot file changed in the last few seconds (the app wrote new data, or a click
    /// patched it): the reload that follows is one someone is waiting on.
    var snapshotChangedRecently: Bool {
        guard let modified = (try? FileManager.default.attributesOfItem(atPath: snapshotURL.path))?[.modificationDate] as? Date
        else { return false }
        return Date().timeIntervalSince(modified) < 5
    }

    func writeSnapshot(_ snapshot: WidgetSnapshot) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try Self.encoder.encode(snapshot).write(to: snapshotURL, options: .atomic)
    }

    // MARK: Commands

    func send(_ command: WidgetCommand) throws {
        try FileManager.default.createDirectory(at: commandsURL, withIntermediateDirectories: true)
        // Named by time so they sort in click order
        let name = String(format: "%.6f-%@.json", command.date.timeIntervalSince1970, UUID().uuidString)
        try Self.encoder.encode(command).write(to: commandsURL.appendingPathComponent(name), options: .atomic)
    }

    /// Commands waiting, oldest first, with their files (delete each once applied)
    func pendingCommands() -> [(file: URL, command: WidgetCommand?)] {
        let files = (try? FileManager.default.contentsOfDirectory(at: commandsURL, includingPropertiesForKeys: nil)) ?? []
        return files
            .filter { $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .map { file in (file, (try? Data(contentsOf: file)).flatMap { try? Self.decoder.decode(WidgetCommand.self, from: $0) }) }
    }
}

/// Links the widget opens: <scheme>://task/<id> and <scheme>://today
enum WidgetLink {
    case task(UUID)
    case today

    func url(scheme: String) -> URL? {
        switch self {
        case let .task(id): return URL(string: "\(scheme)://task/\(id.uuidString)")
        case .today: return URL(string: "\(scheme)://today")
        }
    }

    init?(url: URL) {
        switch url.host {
        case "today": self = .today
        case "task":
            guard let id = UUID(uuidString: url.lastPathComponent) else { return nil }
            self = .task(id)
        default: return nil
        }
    }
}
