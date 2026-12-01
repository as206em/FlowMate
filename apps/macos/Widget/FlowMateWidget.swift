import AppIntents
import AppKit
import SwiftUI
import WidgetKit

// The desktop widget: "Today focus" from the menu bar dropdown. It draws the snapshot the app
// writes into the shared App Group folder and sends its clicks back as commands
// (Sources/Shared/WidgetSnapshot.swift, the app's side is Sources/Widget/WidgetBridge.swift).
// Built by Widget/build-widget.sh into the app's Contents/PlugIns (release and dev builds).

@main
struct FlowMateWidgets: WidgetBundle {
    var body: some Widget {
        TodayFocusWidget()
    }
}

struct TodayFocusWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetSharedFolder.widgetKind, provider: FocusProvider()) { entry in
            FocusWidgetView(entry: entry)
                .containerBackground(for: .widget) { W.canvas }
        }
        .configurationDisplayName(W.isDev ? "Today focus (Dev)" : "Today focus")
        .description("Your running timers and the rest of Today focus.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

// MARK: - Timeline

struct FocusEntry: TimelineEntry {
    let date: Date
    /// nil until the app has written one (it never ran since the widget was added)
    let snapshot: WidgetSnapshot?

    var running: [WidgetSnapshot.Task] { snapshot?.running ?? [] }
    var focus: [WidgetSnapshot.Task] { snapshot?.focus ?? [] }
    var summary: String { snapshot?.summary(at: date) ?? "Today" }
    /// The menu tints the summary red while something is overdue (not known on a stale snapshot)
    var showsOverdue: Bool { snapshot.map { $0.isCurrent(at: date) && $0.summaryTail.contains("overdue") } ?? false }

    func clock(_ task: WidgetSnapshot.Task) -> String { WidgetSnapshot.clock(seconds: task.elapsedSeconds(at: date)) }

    /// Ring fill toward the expected time
    func progress(_ task: WidgetSnapshot.Task) -> Double {
        min(1, task.elapsedSeconds(at: date) / Double(max(1, task.expectedMinutes) * 60))
    }
}

struct FocusProvider: TimelineProvider {
    func placeholder(in context: Context) -> FocusEntry { FocusEntry(date: Date(), snapshot: nil) }

    func getSnapshot(in context: Context, completion: @escaping (FocusEntry) -> Void) {
        completion(FocusEntry(date: Date(), snapshot: WidgetSharedFolder.current?.readSnapshot()))
    }

    /// One entry a minute, so the h:mm clocks tick. Every entry is a full render the system
    /// archives before showing anything (~70 ms each for the large size), and reloads that come
    /// when a timeline runs out are rationed by the system: a long timeline keeps a timer ticking
    /// all day on a few reloads.
    static let entryCount = 60
    /// Right after a change (a click here, or the app writing new data) someone is watching and
    /// waits for every entry, so answer with a few; the full hour comes on the next reload.
    static let entryCountAfterChange = 3

    func getTimeline(in context: Context, completion: @escaping (Timeline<FocusEntry>) -> Void) {
        let now = Date()
        let snapshot = WidgetSharedFolder.current?.readSnapshot()
        let start = Calendar.current.dateInterval(of: .minute, for: now)?.start ?? now
        // Nothing moves without a running timer: one entry until the app writes again or the day ends
        let changedRecently = WidgetClicks.recent || WidgetSharedFolder.current?.snapshotChangedRecently == true
        let count = snapshot?.running.isEmpty != false ? 1
            : (changedRecently ? Self.entryCountAfterChange : Self.entryCount)
        let entries = (0..<count).map { FocusEntry(date: start.addingTimeInterval(Double($0) * 60), snapshot: snapshot) }
        let midnight = Calendar.current.startOfDay(for: now).addingTimeInterval(86_400 + 60)
        completion(Timeline(entries: entries, policy: count == 1 ? .after(midnight) : .atEnd))
    }
}

// MARK: - Buttons

/// Remembers the last click (in the widget's own defaults) so the reload right after it is short
enum WidgetClicks {
    private static let key = "lastClick"

    static func note() { UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: key) }

    static var recent: Bool { Date().timeIntervalSince1970 - UserDefaults.standard.double(forKey: key) < 5 }
}

struct ToggleTimerIntent: AppIntent {
    static var title: LocalizedStringResource = "Start or pause timer"
    static var isDiscoverable = false

    @Parameter(title: "Task")
    var taskID: String

    @Parameter(title: "Start")
    var start: Bool

    init() {}
    init(taskID: UUID, start: Bool) {
        self.taskID = taskID.uuidString
        self.start = start
    }

    func perform() async throws -> some IntentResult {
        guard let id = UUID(uuidString: taskID), let folder = WidgetSharedFolder.current else { return .result() }
        let now = Date()
        // The patch shows the click right away. It goes first: the command wakes the app, which
        // then writes the real snapshot over it
        try folder.sendPatched(WidgetCommand(action: start ? .start : .pause, taskId: id, date: now)) { snapshot in
            start ? snapshot.start(id, at: now) : snapshot.pause(id, at: now)
        }
        WidgetClicks.note()
        return .result()
    }
}

struct PauseAllIntent: AppIntent {
    static var title: LocalizedStringResource = "Pause all timers"
    static var isDiscoverable = false

    func perform() async throws -> some IntentResult {
        guard let folder = WidgetSharedFolder.current else { return .result() }
        let now = Date()
        try folder.sendPatched(WidgetCommand(action: .pauseAll, taskId: nil, date: now)) { snapshot in
            for task in snapshot.running { snapshot.pause(task.id, at: now) }
        }
        WidgetClicks.note()
        return .result()
    }
}

extension WidgetSharedFolder {
    /// Shows the click right away by patching the snapshot, then sends the command. The patch goes
    /// first: the command wakes the app, which then writes the real snapshot over it. If the
    /// command can't be sent the patch is undone (nothing would ever correct it).
    func sendPatched(_ command: WidgetCommand, patch: (inout WidgetSnapshot) -> Void) throws {
        let original = readSnapshot()
        if var snapshot = original {
            patch(&snapshot)
            try? writeSnapshot(snapshot)
        }
        do {
            try send(command)
        } catch {
            if let original { try? writeSnapshot(original) }
            throw error
        }
    }
}

/// The widget's guess at what the app will do with a click, shown until the app's own snapshot lands
extension WidgetSnapshot {
    mutating func start(_ id: UUID, at date: Date) {
        guard let i = focus.firstIndex(where: { $0.id == id }) else { return }
        var task = focus.remove(at: i)
        task.runningSince = date
        running.append(task)
    }

    mutating func pause(_ id: UUID, at date: Date) {
        guard let i = running.firstIndex(where: { $0.id == id }), let since = running[i].runningSince else { return }
        var task = running.remove(at: i)
        let session = max(0, date.timeIntervalSince(since))
        task.spentSeconds += session
        task.runningSince = nil
        trackedTodayBaseSeconds += max(0, date.timeIntervalSince(max(since, day)))
        focus.insert(task, at: 0)
    }
}

// MARK: - Look

/// The Focus tokens, with a dark variant (the app itself is light only)
enum W {
    static let canvas = dynamic(0xFBFBFA, 0x1E1E20)
    static let text = dynamic(0x18181B, 0xF2F2F3)
    static let text2 = dynamic(0x4F4F58, 0xC4C4CA)
    static let text3 = dynamic(0x6E6E78, 0x9A9AA3)
    static let track = dynamic(0xE4E4E0, 0x3A3A3E)
    static let live = Color(nsColor: NSColor(srgbRed: 0xF0 / 255, green: 0x53 / 255, blue: 0x2F / 255, alpha: 1))
    static let liveText = dynamic(0xC93C1B, 0xFF7A55)
    static let liveSoft = live.opacity(0.09)
    static let risk = dynamic(0xDC2626, 0xF87171)
    /// Focus "done" violet: the DEV tag (not red or orange, which mean overdue and running)
    static let done = dynamic(0x6D5AE6, 0xA597FF)

    static func dynamic(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
                           green: CGFloat((hex >> 8) & 0xFF) / 255,
                           blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        })
    }

    static func hex(_ hex: UInt32) -> Color {
        Color(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }

    static func duration(_ minutes: Int) -> String { WidgetSnapshot.duration(minutes: minutes) }

    static let caption = Font.system(size: 10, weight: .semibold)

    /// A dev build's widget (FlowMate Dev): tagged DEV so it can't be mistaken for the release's
    static let isDev = Bundle.main.object(forInfoDictionaryKey: "FlowMateChannel") as? String == "dev"
    /// The dev build's branch ("macos-widget-complexity"), as under the dev app's name
    static let buildLabel: String? = {
        guard isDev, let label = Bundle.main.object(forInfoDictionaryKey: "BuildLabel") as? String, !label.isEmpty else { return nil }
        return label
    }()

    /// Clicks outside a task row open the Today page. Each view sets exactly one widgetURL
    /// (WidgetKit leaves the result undefined with more than one).
    static var todayLink: URL? { WidgetSharedFolder.urlScheme.flatMap { WidgetLink.today.url(scheme: $0) } }

    static func link(_ task: WidgetSnapshot.Task) -> URL? {
        WidgetSharedFolder.urlScheme.flatMap { WidgetLink.task(task.id).url(scheme: $0) }
    }
}

// MARK: - Views

struct FocusWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: FocusEntry

    var body: some View {
        switch family {
        case .systemSmall: SmallFocusView(entry: entry)
        case .systemMedium: ListFocusView(entry: entry, rows: 3, showsCaption: false)
        default: ListFocusView(entry: entry, rows: 7, showsCaption: true)
        }
    }
}

/// Why the list is empty, in the menu's words
struct EmptyFocusText: View {
    let entry: FocusEntry

    var body: some View {
        Text(message)
            .font(.system(size: 12))
            .foregroundColor(W.text3)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var message: String {
        guard let snapshot = entry.snapshot else { return "Open FlowMate to show Today focus here." }
        if !snapshot.hasProjects { return "No projects yet. A project holds tasks, sprints and timers." }
        return "Nothing in Today focus. Pin tasks to Today in FlowMate (⌘T), or start a timer on any task."
    }
}

/// Small: the first running task with a big clock, else the top of Today focus
struct SmallFocusView: View {
    let entry: FocusEntry

    var body: some View {
        if let task = entry.running.first {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 5) {
                    Circle().fill(W.live).frame(width: 6, height: 6)
                    Text(entry.running.count > 1 ? "\(entry.running.count) RUNNING" : "NOW")
                        .font(W.caption).tracking(0.5).foregroundColor(W.liveText)
                        .lineLimit(1)
                        .fixedSize()
                    Spacer()
                    DevTag()
                    if let project = task.project { ProjectTile(project: project, size: 14) }
                }
                Text(task.title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(W.text)
                    .lineLimit(2)
                    .padding(.top, 6)
                if let project = task.project {
                    Text(project.name)
                        .font(.system(size: 11))
                        .foregroundColor(W.text3)
                        .lineLimit(1)
                        .padding(.top, 2)
                }
                Spacer(minLength: 4)
                HStack(alignment: .bottom) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(entry.clock(task))
                            .font(.system(size: 28, weight: .semibold).monospacedDigit())
                            .foregroundColor(W.liveText)
                            .widgetAccentable()
                        Text("of \(W.duration(task.expectedMinutes))")
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundColor(W.text3)
                    }
                    Spacer()
                    TimerRing(task: task, entry: entry, size: 36)
                }
            }
            .widgetURL(W.link(task))
        } else {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 4) {
                    Text(entry.summary)
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundColor(W.text2)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    DevTag()
                }
                Spacer(minLength: 4)
                if let next = entry.focus.first {
                    Text("TODAY FOCUS").font(W.caption).tracking(0.5).foregroundColor(W.text3)
                    Text(next.title)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(W.text)
                        .lineLimit(2)
                        .padding(.top, 3)
                    HStack(alignment: .bottom) {
                        VStack(alignment: .leading, spacing: 2) {
                            ProjectLine(task: next, showsReason: false)
                            if let reason = next.reason {
                                Text(reason)
                                    .font(.system(size: 11))
                                    .foregroundColor(next.risk ? W.risk : W.text3)
                                    .lineLimit(1)
                            }
                        }
                        Spacer(minLength: 4)
                        TimerRing(task: next, entry: entry, size: 36)
                    }
                    .padding(.top, 6)
                } else {
                    EmptyFocusText(entry: entry)
                    Spacer(minLength: 0)
                }
            }
            .widgetURL(entry.focus.first.flatMap(W.link) ?? W.todayLink)
        }
    }
}

/// Medium and large: summary, running timers, then the rest of Today focus
struct ListFocusView: View {
    let entry: FocusEntry
    let rows: Int
    let showsCaption: Bool

    var body: some View {
        let running = Array(entry.running.prefix(rows))
        let focus = Array(entry.focus.prefix(max(0, rows - running.count)))
        let hidden = entry.running.count + entry.focus.count - running.count - focus.count
        VStack(alignment: .leading, spacing: 6) {
            header
            if showsCaption {
                caption
            }
            if running.isEmpty && focus.isEmpty {
                EmptyFocusText(entry: entry)
                    .padding(.horizontal, 8)
                    .padding(.top, 4)
            }
            ForEach(running) { RunningRow(task: $0, entry: entry) }
            ForEach(focus) { TaskRow(task: $0, entry: entry) }
            Spacer(minLength: 0)
            if showsCaption && (hidden > 0 || W.buildLabel != nil) {
                HStack(spacing: 6) {
                    if hidden > 0 {
                        Text("+\(hidden) more in Today")
                    }
                    Spacer(minLength: 4)
                    if let label = W.buildLabel {
                        Text("Dev · \(label)")
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                .font(.system(size: 11))
                .foregroundColor(W.text3)
                .padding(.horizontal, 8)
            }
        }
        .widgetURL(W.todayLink)
    }

    private var header: some View {
        HStack(spacing: 6) {
            Image(systemName: "sun.max")
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(W.text2)
            Text(entry.summary)
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .foregroundColor(entry.showsOverdue ? W.risk : W.text2)
                .lineLimit(1)
            DevTag()
            Spacer()
            if !entry.running.isEmpty {
                Button(intent: PauseAllIntent()) {
                    Text("Pause all").font(.system(size: 11)).foregroundColor(W.text3)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var caption: some View {
        HStack(spacing: 6) {
            Text("TODAY FOCUS").font(W.caption).tracking(0.5).foregroundColor(W.text3)
            if !entry.running.isEmpty {
                Text("· \(entry.running.count) RUNNING").font(W.caption).tracking(0.5).foregroundColor(W.liveText)
            }
        }
        .padding(.top, 2)
    }
}

struct RunningRow: View {
    let task: WidgetSnapshot.Task
    let entry: FocusEntry

    var body: some View {
        HStack(spacing: 10) {
            TimerRing(task: task, entry: entry, size: 30)
            TaskTitleLink(task: task) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(task.title)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(W.text)
                        .lineLimit(1)
                    Text([task.project?.name, "\(W.duration(task.expectedMinutes)) expected"].compactMap { $0 }.joined(separator: " · "))
                        .font(.system(size: 11))
                        .foregroundColor(W.text3)
                        .lineLimit(1)
                }
            }
            Text(entry.clock(task))
                .font(.system(size: 17, weight: .semibold).monospacedDigit())
                .foregroundColor(W.liveText)
                .widgetAccentable()
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 8).fill(W.liveSoft))
    }
}

struct TaskRow: View {
    let task: WidgetSnapshot.Task
    let entry: FocusEntry

    var body: some View {
        let seconds = task.elapsedSeconds(at: entry.date)
        HStack(spacing: 10) {
            TimerRing(task: task, entry: entry, size: 26)
            TaskTitleLink(task: task) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(task.title)
                        .font(.system(size: 13))
                        .foregroundColor(W.text)
                        .lineLimit(1)
                    ProjectLine(task: task, showsReason: true)
                }
            }
            Text(seconds >= 60 ? "\(WidgetSnapshot.clock(seconds: seconds)) / \(W.duration(task.expectedMinutes))" : W.duration(task.expectedMinutes))
                .font(.system(size: 11).monospacedDigit())
                .foregroundColor(W.text3)
        }
        .padding(.horizontal, 8)
    }
}

/// "DEV" on a dev build's widget; nothing on the release's
struct DevTag: View {
    var body: some View {
        if W.isDev {
            Text("DEV")
                .font(.system(size: 9, weight: .bold))
                .tracking(0.5)
                .foregroundColor(W.done)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(Capsule().fill(W.done.opacity(0.14)))
                .fixedSize()
        }
    }
}

/// A row's title and details: a click opens the task in FlowMate
struct TaskTitleLink<Content: View>: View {
    let task: WidgetSnapshot.Task
    @ViewBuilder let content: Content

    var body: some View {
        let label = content.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        if let url = W.link(task) {
            Link(destination: url) { label }
        } else {
            label
        }
    }
}

/// "▣ Liloxi · Due today"
struct ProjectLine: View {
    let task: WidgetSnapshot.Task
    let showsReason: Bool

    var body: some View {
        let reason = showsReason ? task.reason : nil
        HStack(spacing: 4) {
            if let project = task.project {
                ProjectTile(project: project, size: 11)
                Text(project.name).lineLimit(1)
                if reason != nil { Text("·") }
            }
            if let reason {
                Text(reason)
                    .foregroundColor(task.risk ? W.risk : W.text3)
                    .lineLimit(1)
            }
        }
        .font(.system(size: 11))
        .foregroundColor(W.text3)
    }
}

/// The project's emoji, symbol or first letter on its color (FocusProjectTile in the app)
struct ProjectTile: View {
    let project: WidgetSnapshot.Project
    let size: CGFloat

    var body: some View {
        let color = W.hex(project.colorHex)
        Group {
            if let emoji = project.emoji {
                Text(emoji).font(.system(size: size * 0.7))
            } else if let symbol = project.symbol, NSImage(systemSymbolName: symbol, accessibilityDescription: nil) != nil {
                Image(systemName: symbol).font(.system(size: size * 0.55, weight: .semibold)).foregroundColor(color)
            } else {
                Text(String(project.name.prefix(1)).uppercased())
                    .font(.system(size: size * 0.6, weight: .bold))
                    .foregroundColor(color)
            }
        }
        .frame(width: size, height: size)
        .background(RoundedRectangle(cornerRadius: size * 0.28).fill(color.opacity(0.18)))
    }
}

/// Play / pause in a ring that fills with time spent against the estimate. A Toggle, not a Button:
/// the system flips a widget toggle the moment it's clicked, before the intent runs and the
/// widget reloads, so the ring answers instantly.
struct TimerRing: View {
    let task: WidgetSnapshot.Task
    let entry: FocusEntry
    let size: CGFloat

    var body: some View {
        Toggle(isOn: task.isRunning, intent: ToggleTimerIntent(taskID: task.id, start: !task.isRunning)) {
            Text(task.isRunning ? "Pause \(task.title)" : "Start \(task.title)")
        }
        .toggleStyle(RingToggleStyle(progress: entry.progress(task), size: size))
        .accessibilityLabel(task.isRunning ? "Pause \(task.title)" : "Start \(task.title)")
    }
}

struct RingToggleStyle: ToggleStyle {
    let progress: Double
    let size: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        let on = configuration.isOn
        return Button { configuration.isOn.toggle() } label: {
            ZStack {
                Circle().stroke(W.track, lineWidth: 2.5)
                Circle()
                    .trim(from: 0, to: progress)
                    .stroke(on ? W.live : W.text3, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .widgetAccentable()
                Image(systemName: on ? "pause.fill" : "play.fill")
                    .font(.system(size: size * 0.32, weight: .bold))
                    .foregroundColor(on ? W.liveText : W.text2)
                    .offset(x: on ? 0 : size * 0.03)
            }
            .frame(width: size, height: size)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
    }
}
