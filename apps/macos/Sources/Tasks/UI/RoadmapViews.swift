import AppKit
import SwiftUI

/// The milestone sheet: a new milestone of a project, or editing one.
struct MilestoneEditRequest: Identifiable, Equatable {
    let id = UUID()
    let projectId: UUID
    /// nil: a new one
    var milestoneId: UUID?
}

extension Milestone {
    /// Its roadmap color
    var color: Color { Color(hex: colorHex ?? MilestoneRules.palette[0]) }
    /// Its color made darker, for text on white
    var textColor: Color { Color(hex: colorHex ?? MilestoneRules.palette[0], darkenedBy: 0.2) }
}

// MARK: - Small parts

/// The roadmap's diamond in the milestone's own color: a halo on the next one up, a red ring when
/// overdue, a check once reached.
struct MilestoneDiamond: View {
    let color: Color
    var size: CGFloat = 10
    var reached = false
    var halo = false
    var overdue = false

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.18)
            .fill(color.opacity(reached ? 0.55 : 1))
            .frame(width: size, height: size)
            .rotationEffect(.degrees(45))
            .background {
                if halo || overdue {
                    RoundedRectangle(cornerRadius: size * 0.3)
                        .strokeBorder(overdue ? Focus.risk : color.opacity(0.4), lineWidth: 2)
                        .frame(width: size + 8, height: size + 8)
                        .rotationEffect(.degrees(45))
                }
            }
            .overlay {
                if reached {
                    Image(systemName: "checkmark").font(.system(size: size * 0.62, weight: .heavy)).foregroundColor(.white)
                }
            }
            .frame(width: size * 1.6, height: size * 1.6)
            .accessibilityHidden(true)
    }

    static func of(_ summary: MilestoneSummary, nextUp: Bool, size: CGFloat = 10) -> MilestoneDiamond {
        MilestoneDiamond(color: summary.milestone.color, size: size, reached: summary.milestone.isReached,
                         halo: nextUp, overdue: summary.health == .overdue)
    }
}

/// On track, At risk, Overdue, Reached as a tinted chip
struct MilestoneHealthChip: View {
    let health: MilestoneHealth

    var body: some View {
        let tint: Focus.Tint = {
            switch health {
            case .onTrack: return Focus.Tint(icon: Focus.ok, fill: Focus.ok.opacity(0.10), text: Focus.ok, border: Focus.ok.opacity(0.28))
            case .atRisk: return Focus.progressTint
            case .overdue: return Focus.riskTint
            case .reached: return Focus.doneTint
            case .undated: return Focus.neutralTint
            }
        }()
        Text(health.title)
            .font(.system(size: 12, weight: .medium))
            .foregroundColor(tint.text)
            .padding(.horizontal, 7)
            .frame(height: Focus.tagHeight)
            .background(RoundedRectangle(cornerRadius: Focus.radiusTag).fill(tint.fill))
            .overlay(RoundedRectangle(cornerRadius: Focus.radiusTag).strokeBorder(tint.border, lineWidth: 1))
            .fixedSize()
    }
}

/// A progress bar in the milestone's color
struct MilestoneProgressBar: View {
    let fraction: Double
    let color: Color
    var height: CGFloat = 6

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(color.opacity(0.15))
                Capsule().fill(color).frame(width: max(0, min(1, fraction)) * geo.size.width).opacity(fraction > 0 ? 1 : 0)
            }
        }
        .frame(height: height)
        .accessibilityElement()
        .accessibilityLabel("Progress")
        .accessibilityValue("\(Int((max(0, min(1, fraction)) * 100).rounded())) percent")
    }
}

enum RoadmapFormat {
    /// "Dec 20"
    static func day(_ date: Date) -> String { SprintState.shortDate(date) }

    /// "Fri"
    static func weekday(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "EEE"
        return f.string(from: date)
    }

    static func days(to target: Date, today: Date = Date(), calendar: Calendar = .current) -> Int {
        calendar.dateComponents([.day], from: calendar.startOfDay(for: today), to: calendar.startOfDay(for: target)).day ?? 0
    }

    /// "9 days left", "Due today", "3 days late"
    static func countdown(_ target: Date, today: Date = Date(), calendar: Calendar = .current) -> String {
        let days = days(to: target, today: today, calendar: calendar)
        switch days {
        case 0: return "Due today"
        case 1: return "1 day left"
        case 2...: return "\(days) days left"
        case -1: return "1 day late"
        default: return "\(-days) days late"
        }
    }

    /// "6d", "today", "3d late"
    static func shortCountdown(_ target: Date, today: Date = Date()) -> String {
        let days = days(to: target, today: today)
        switch days {
        case 0: return "today"
        case 1...: return "\(days)d"
        default: return "\(-days)d late"
        }
    }
}

/// The actions every milestone offers, for a ⋯ menu or a context menu.
struct MilestoneActions: View {
    @EnvironmentObject private var store: TaskStore
    @EnvironmentObject private var model: TasksViewModel
    let milestone: Milestone
    let projectId: UUID

    var body: some View {
        Button("Edit…") { model.milestoneEditor = MilestoneEditRequest(projectId: projectId, milestoneId: milestone.id) }
        if milestone.isReached {
            Button("Reopen") { store.reopenMilestone(milestone.id, in: projectId) }
        } else {
            Button("Mark reached") { store.reachMilestone(milestone.id, in: projectId) }
        }
        Divider()
        Button("Delete milestone", role: .destructive) { store.deleteMilestone(milestone.id, in: projectId) }
    }
}

private struct MilestoneMenuButton: View {
    let milestone: Milestone
    let projectId: UUID

    var body: some View {
        Menu {
            MilestoneActions(milestone: milestone, projectId: projectId)
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(Focus.text2)
                .frame(width: 26, height: 26)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Milestone actions")
        .accessibilityLabel("Milestone actions")
    }
}

// MARK: - A project's Roadmap tab

/// A project › Roadmap: milestones down a dated line (Today marked on it), each in its own color,
/// the line leading to a milestone in that milestone's color. Undated ones (from before dates were
/// required) ask for a date above it; reached ones fold up below it.
struct ProjectRoadmapView: View {
    @EnvironmentObject private var store: TaskStore
    @EnvironmentObject private var model: TasksViewModel
    let projectId: UUID

    /// Cards opened (or, for the next one up, closed) by hand
    @State private var toggled: Set<UUID> = []
    @State private var showingReached = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var content: some View {
        if let project = store.project(projectId) {
            // The same Markdown description as the project panel: what this project is about
            MarkdownDescriptionSection(
                title: "About this project",
                text: project.notes,
                dictationId: "project-notes-\(project.id)",
                placeholder: "What this project does and why: the goal, who it's for, links. Double-click to write; type @ to mention a project, milestone or task.",
                onChange: { store.setProjectNotes(project.id, $0) },
                onToggleLine: { line in
                    store.setProjectNotes(project.id, MarkdownChecklist.toggling(line: line, in: project.notes))
                },
                onEscape: {},
                minHeight: 80
            )
            .padding(.bottom, 18)
            .zIndex(1)
        }
        if let roadmap = store.roadmap(of: projectId) {
            if roadmap.isEmpty {
                FocusEmptyState(
                    systemImage: "flag",
                    title: "No roadmap yet",
                    message: "Add the next step this project should reach: a name, a “done when” line and the day you want it done. Line up the steps after it on their own dates.",
                    actionTitle: "Add milestone",
                    action: { model.milestoneEditor = MilestoneEditRequest(projectId: projectId) }
                ) { EmptyView() }
                    .padding(20)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .focusPanel()
            } else {
                VStack(alignment: .leading, spacing: 18) {
                    if !roadmap.undated.isEmpty { UndatedMilestonesNotice(projectId: projectId, undated: roadmap.undated) }
                    RoadmapRail(roadmap: roadmap, toggled: $toggled)
                    if !roadmap.reached.isEmpty { reachedSection(roadmap.reached) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func reachedSection(_ reached: [MilestoneSummary]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Button { withAnimation(Focus.hoverAnimation) { showingReached.toggle() } } label: {
                HStack(spacing: 6) {
                    Image(systemName: showingReached ? "chevron.down" : "chevron.right").font(.system(size: 10, weight: .semibold))
                    Text("Reached · \(reached.count)").font(Focus.caption).tracking(0.5)
                }
                .foregroundColor(Focus.text3)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if showingReached {
                ForEach(reached.reversed()) { ReachedMilestoneRow(summary: $0) }
            }
        }
    }
}

/// Undated milestones (made before dates were required), each with a date field
private struct UndatedMilestonesNotice: View {
    @EnvironmentObject private var store: TaskStore
    let projectId: UUID
    let undated: [MilestoneSummary]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "calendar.badge.exclamationmark").foregroundColor(Focus.progress)
                Text(undated.count == 1 ? "1 milestone needs a date" : "\(undated.count) milestones need a date")
                    .font(Focus.rowStrong).foregroundColor(Focus.text)
                Text("Milestones are steps on dates: pick a day to put it on the roadmap.")
                    .font(Focus.meta).foregroundColor(Focus.text3).lineLimit(1)
            }
            ForEach(undated) { summary in
                let m = summary.milestone
                HStack(spacing: 10) {
                    MilestoneDiamond(color: m.color, size: 9)
                    Text(m.title).font(Focus.row).foregroundColor(Focus.text).lineLimit(1)
                    Spacer(minLength: 8)
                    DateField(date: nil, placeholder: "Set date", allowsClear: false, accessibilityName: "Date for \(m.title)") { date in
                        if let date { store.updateMilestone(m.id, in: projectId, targetDate: date) }
                    }
                    .frame(width: 190)
                    MilestoneMenuButton(milestone: m, projectId: projectId)
                }
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: Focus.radiusPanel).fill(Focus.progressTint.fill))
        .overlay(RoundedRectangle(cornerRadius: Focus.radiusPanel).strokeBorder(Focus.progressTint.border, lineWidth: 1))
    }
}

/// The dated line: Today and each upcoming milestone in date order, then a row to add one.
private struct RoadmapRail: View {
    @EnvironmentObject private var model: TasksViewModel
    let roadmap: ProjectRoadmap
    @Binding var toggled: Set<UUID>

    static let dateWidth: CGFloat = 104
    static let railWidth: CGFloat = 36

    enum Item: Identifiable {
        case today
        case milestone(MilestoneSummary)

        var id: String {
            switch self {
            case .today: return "today"
            case let .milestone(s): return s.id.uuidString
            }
        }

        var color: Color? {
            if case let .milestone(s) = self { return s.milestone.color }
            return nil
        }
    }

    private var items: [Item] {
        let today = Calendar.current.startOfDay(for: Date())
        var items = roadmap.upcoming.map { Item.milestone($0) }
        let at = roadmap.upcoming.firstIndex { ($0.milestone.targetDate ?? .distantFuture) >= today } ?? items.endIndex
        items.insert(.today, at: at)
        return items
    }

    /// The color of the line leading into item `i`: the first milestone at or after it
    private func leadColor(_ items: [Item], from i: Int) -> Color? {
        guard i < items.count else { return nil }
        return items[i...].lazy.compactMap(\.color).first
    }

    var body: some View {
        let items = items
        let nextUp = roadmap.nextUp?.id
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
                let top = i > 0 ? leadColor(items, from: i) : nil
                let bottom = leadColor(items, from: i + 1)
                switch item {
                case .today:
                    todayRow(top: top, bottom: bottom)
                case let .milestone(summary):
                    let isNextUp = summary.id == nextUp
                    let expanded = isNextUp != toggled.contains(summary.id)
                    milestoneRow(summary, isNextUp: isNextUp, top: top, bottom: bottom) {
                        MilestoneCard(summary: summary, isNextUp: isNextUp, expanded: expanded) {
                            withAnimation(Focus.hoverAnimation) {
                                if toggled.contains(summary.id) { toggled.remove(summary.id) } else { toggled.insert(summary.id) }
                            }
                        }
                    }
                }
            }
            addRow
        }
    }

    private func rail<Marker: View>(top: Color?, bottom: Color?, markerY: CGFloat, markerSize: CGFloat,
                                    @ViewBuilder marker: () -> Marker) -> some View {
        VStack(spacing: 0) {
            Rectangle().fill(top ?? .clear).frame(width: 3, height: max(0, markerY - markerSize / 2))
            marker().frame(width: Self.railWidth, height: markerSize)
            Rectangle().fill(bottom ?? .clear).frame(width: 3).frame(maxHeight: .infinity)
        }
        .frame(width: Self.railWidth)
    }

    private func todayRow(top: Color?, bottom: Color?) -> some View {
        HStack(spacing: 0) {
            Text("Today · \(RoadmapFormat.day(Date()))")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(Focus.liveText)
                .frame(width: Self.dateWidth - 12, alignment: .trailing)
                .padding(.trailing, 12)
            rail(top: top, bottom: bottom, markerY: 17, markerSize: 12) {
                Circle().fill(Focus.live).frame(width: 10, height: 10)
                    .background(Circle().fill(Focus.live.opacity(0.15)).frame(width: 18, height: 18))
            }
            Rectangle().fill(Focus.live.opacity(0.3)).frame(height: 1).padding(.leading, 8)
        }
        .frame(height: 34)
    }

    private func milestoneRow<Card: View>(_ summary: MilestoneSummary, isNextUp: Bool, top: Color?, bottom: Color?,
                                          @ViewBuilder card: () -> Card) -> some View {
        let m = summary.milestone
        let date = m.targetDate ?? Date()
        let overdue = summary.health == .overdue
        return HStack(alignment: .top, spacing: 0) {
            VStack(alignment: .trailing, spacing: 2) {
                Text(RoadmapFormat.day(date))
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(overdue ? Focus.risk : m.textColor)
                Text("\(RoadmapFormat.weekday(date)) · \(RoadmapFormat.countdown(date).lowercased())")
                    .font(.system(size: 12))
                    .foregroundColor(overdue ? Focus.risk : Focus.text3)
                    .lineLimit(1)
            }
            .frame(width: Self.dateWidth - 12, alignment: .trailing)
            .padding(.trailing, 12)
            .padding(.top, 20)
            rail(top: top, bottom: bottom, markerY: 34, markerSize: 22) {
                MilestoneDiamond.of(summary, nextUp: isNextUp, size: 13)
            }
            card()
                .padding(.leading, 8)
                .padding(.vertical, 8)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var addRow: some View {
        HStack(spacing: 0) {
            Color.clear.frame(width: Self.dateWidth, height: 1)
            RoundedRectangle(cornerRadius: 2.5)
                .strokeBorder(Focus.lineStrong, style: StrokeStyle(lineWidth: 1.5, dash: [3, 2]))
                .frame(width: 12, height: 12)
                .rotationEffect(.degrees(45))
                .frame(width: Self.railWidth)
            Button { model.milestoneEditor = MilestoneEditRequest(projectId: roadmap.project.id) } label: {
                Label(addTitle, systemImage: "plus").font(Focus.control)
            }
            .buttonStyle(.focus(.ghost, compact: true))
            .padding(.leading, 4)
        }
        .frame(height: 48)
    }

    private var addTitle: String {
        guard let last = roadmap.upcoming.last?.milestone.targetDate else { return "Add milestone" }
        return "Add a milestone after \(RoadmapFormat.day(last))"
    }
}

/// An upcoming milestone on the rail. The next one up shows its tasks; the others open on demand.
private struct MilestoneCard: View {
    @EnvironmentObject private var model: TasksViewModel
    let summary: MilestoneSummary
    let isNextUp: Bool
    let expanded: Bool
    let toggle: () -> Void

    var body: some View {
        let m = summary.milestone
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Button { model.milestoneEditor = MilestoneEditRequest(projectId: summary.projectId, milestoneId: m.id) } label: {
                    Text(m.title)
                        .font(isNextUp ? Focus.header : Focus.groupTitle)
                        .foregroundColor(Focus.text)
                        .lineLimit(1)
                }
                .buttonStyle(.plain)
                .help("Edit milestone")
                .layoutPriority(1)
                if isNextUp {
                    Text("Next up")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundColor(m.textColor)
                        .padding(.horizontal, 7)
                        .frame(height: 20)
                        .background(RoundedRectangle(cornerRadius: Focus.radiusTag).fill(m.color.opacity(0.12)))
                        .fixedSize()
                }
                if summary.health == .overdue || summary.health == .atRisk { MilestoneHealthChip(health: summary.health) }
                Spacer(minLength: 8)
                Button(action: toggle) {
                    HStack(spacing: 5) {
                        Text(summary.progressLabel).font(Focus.meta).foregroundColor(Focus.text2)
                        Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.system(size: 9, weight: .semibold))
                            .foregroundColor(Focus.text3)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .fixedSize()
                .help(expanded ? "Hide tasks" : "Show tasks")
                MilestoneMenuButton(milestone: m, projectId: summary.projectId)
            }
            if !m.doneWhen.isEmpty {
                (Text("Done when · ").foregroundColor(Focus.text3) + Text(m.doneWhen).foregroundColor(Focus.text2))
                    .font(Focus.meta)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if summary.total > 0 || isNextUp {
                MilestoneProgressBar(fraction: summary.fraction, color: m.color, height: 5)
            }
            if expanded { MilestoneTasksBox(milestone: m, projectId: summary.projectId) }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
        .background(Focus.raised)
        .overlay(alignment: .top) { if isNextUp { m.color.frame(height: 3) } }
        .clipShape(RoundedRectangle(cornerRadius: Focus.radiusPanel))
        .overlay(RoundedRectangle(cornerRadius: Focus.radiusPanel).strokeBorder(Focus.hairline, lineWidth: 1))
        .contextMenu { MilestoneActions(milestone: m, projectId: summary.projectId) }
    }
}

/// A milestone's tasks, with a field to add one
private struct MilestoneTasksBox: View {
    @EnvironmentObject private var store: TaskStore
    let milestone: Milestone
    let projectId: UUID

    @State private var newTask = ""
    @State private var showingDone = false
    @FocusState private var adding: Bool

    var body: some View {
        let tasks = store.tasks(ofMilestone: milestone.id, in: projectId)
        let open = tasks.filter { !$0.isClosed }
        let done = tasks.filter(\.isDone)
        VStack(spacing: 0) {
            ForEach(open) { MilestoneTaskRow(task: $0) }
            if showingDone { ForEach(done) { MilestoneTaskRow(task: $0) } }
            HStack(spacing: 8) {
                Image(systemName: "plus").font(.system(size: 11, weight: .semibold)).foregroundColor(Focus.text3)
                TextField("Add a task to this milestone", text: $newTask)
                    .textFieldStyle(.plain)
                    .font(Focus.row)
                    .focused($adding)
                    .onSubmit(add)
                if !done.isEmpty {
                    Button(showingDone ? "Hide \(done.count) done" : "Show \(done.count) done") { showingDone.toggle() }
                        .buttonStyle(.plain)
                        .font(Focus.meta)
                        .foregroundColor(Focus.text3)
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 38)
        }
        .background(RoundedRectangle(cornerRadius: Focus.radiusControl).fill(Focus.canvas))
        .overlay(RoundedRectangle(cornerRadius: Focus.radiusControl).strokeBorder(Focus.hairline, lineWidth: 1))
    }

    private func add() {
        let title = newTask
        store.undoGroup("Add task") {
            if let id = store.addTask(title: title, projectId: projectId) {
                store.setMilestone([id], milestone.id)
            }
        }
        newTask = ""
        adding = true
    }
}

private struct MilestoneTaskRow: View {
    @EnvironmentObject private var store: TaskStore
    @EnvironmentObject private var model: TasksViewModel
    let task: TaskItem

    var body: some View {
        Button { model.openTask(task.id) } label: {
            HStack(spacing: 10) {
                WorkflowStatusIcon(status: store.status(of: task), size: 15)
                Text(task.title)
                    .font(Focus.row)
                    .foregroundColor(task.isClosed ? Focus.text3 : Focus.text)
                    .strikethrough(task.isDone, color: Focus.text3)
                    .lineLimit(1)
                Spacer(minLength: 8)
                if store.usesSprints(task.projectId) {
                    Text(store.sprintTitle(store.sprintChoice(of: task))).font(Focus.meta).foregroundColor(Focus.text3)
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 38)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .bottom) { FocusDivider() }
        .help("Open task")
    }
}

private struct ReachedMilestoneRow: View {
    let summary: MilestoneSummary

    var body: some View {
        let m = summary.milestone
        HStack(spacing: 10) {
            MilestoneDiamond(color: m.color, size: 10, reached: true)
            Text(m.title).font(Focus.rowStrong).foregroundColor(Focus.text2)
            Text("reached \(m.reachedAt.map(RoadmapFormat.day) ?? "")" + (summary.total > 0 ? " · \(summary.total) tasks" : ""))
                .font(Focus.meta).foregroundColor(Focus.text3)
            Spacer(minLength: 8)
            MilestoneMenuButton(milestone: m, projectId: summary.projectId)
        }
        .padding(.leading, 12)
        .padding(.trailing, 8)
        .frame(height: 38)
        .background(RoundedRectangle(cornerRadius: Focus.radiusCard).fill(Focus.sidebar))
        .contextMenu { MilestoneActions(milestone: m, projectId: summary.projectId) }
    }
}

// MARK: - All projects › Roadmap

/// Every project's milestones on one timeline: the next ones up as chips, a lane per project with
/// a roadmap, and the projects without one in a single row.
struct RoadmapsOverview: View {
    @EnvironmentObject private var store: TaskStore
    @EnvironmentObject private var model: TasksViewModel
    @AppStorage("roadmapSpanMonths") private var spanMonths = 3

    var body: some View {
        let roadmaps = store.roadmaps()
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 12) {
                summaryChips(roadmaps)
                Spacer(minLength: 8)
                FocusTabs(options: [(1, "1M"), (3, "3M"), (6, "6M"), (12, "1Y")], selection: $spanMonths)
                    .fixedSize()
                    .help("How far the timeline reaches")
            }
            RoadmapTimeline(roadmaps: roadmaps.filter { !$0.isEmpty }, empty: roadmaps.filter(\.isEmpty), spanMonths: spanMonths)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func summaryChips(_ roadmaps: [ProjectRoadmap]) -> some View {
        let nextUps = roadmaps.compactMap { r in r.nextUp.map { (r.project, $0) } }
            .sorted { ($0.1.milestone.targetDate ?? .distantFuture) < ($1.1.milestone.targetDate ?? .distantFuture) }
        let overdue = roadmaps.flatMap(\.upcoming).filter { $0.health == .overdue }
        let undated = roadmaps.flatMap(\.undated)
        return FlowRow(spacing: 8) {
            ForEach(Array(nextUps.prefix(3)), id: \.1.id) { project, summary in
                NextUpChip(project: project, summary: summary)
            }
            if !overdue.isEmpty { FocusTag(text: "\(overdue.count) overdue", systemImage: "exclamationmark.circle", risk: true) }
            if !undated.isEmpty {
                FocusTag(text: undated.count == 1 ? "1 milestone needs a date" : "\(undated.count) milestones need a date", systemImage: "calendar")
            }
            if nextUps.isEmpty, overdue.isEmpty, undated.isEmpty { FocusTag(text: "Nothing ahead yet") }
        }
    }
}

/// "◆ Deploy · Arabicwithtoqa.com · Fri, Dec 18 · 6 days left"
private struct NextUpChip: View {
    @EnvironmentObject private var model: TasksViewModel
    let project: Project
    let summary: MilestoneSummary

    var body: some View {
        let m = summary.milestone
        let date = m.targetDate ?? Date()
        Button { model.showRoadmap(of: project.id) } label: {
            HStack(spacing: 8) {
                MilestoneDiamond(color: m.color, size: 8)
                Text(m.title).font(.system(size: 13, weight: .semibold)).foregroundColor(Focus.text).lineLimit(1)
                Text("\(project.name) · \(RoadmapFormat.weekday(date)), \(RoadmapFormat.day(date)) · \(RoadmapFormat.countdown(date))")
                    .font(Focus.meta)
                    .foregroundColor(summary.health == .overdue ? Focus.risk : Focus.text2)
                    .lineLimit(1)
            }
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(RoundedRectangle(cornerRadius: Focus.radiusCard).fill(Focus.raised))
            .overlay(RoundedRectangle(cornerRadius: Focus.radiusCard).strokeBorder(Focus.hairline, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Open \(project.name)'s roadmap")
    }
}

/// A month ruler, a lane per project with its dated milestones joined by a line in their colors,
/// and one Today line. No grid in the lanes.
private struct RoadmapTimeline: View {
    @EnvironmentObject private var model: TasksViewModel
    let roadmaps: [ProjectRoadmap]
    let empty: [ProjectRoadmap]
    let spanMonths: Int

    static let labelWidth: CGFloat = 240
    static let laneHeight: CGFloat = 96

    var body: some View {
        let range = Self.range(spanMonths: spanMonths)
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                FocusCaption(text: "Project").frame(width: Self.labelWidth, alignment: .leading).padding(.leading, 18)
                GeometryReader { geo in ruler(range, width: geo.size.width) }
                    .frame(height: 38)
                    .padding(.trailing, 28)
            }
            .overlay(alignment: .bottom) { FocusDivider() }
            ForEach(roadmaps) { roadmap in
                RoadmapLane(roadmap: roadmap, range: range, labelWidth: Self.labelWidth)
                    .frame(height: Self.laneHeight)
                    .overlay(alignment: .bottom) { FocusDivider() }
            }
            if !empty.isEmpty { emptyRow }
            legend
        }
        .focusPanel()
    }

    private func ruler(_ range: Range, width: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(range.ticks, id: \.date) { tick in
                let x = Self.x(tick.date, in: range, width: width)
                Text(tick.label)
                    .font(tick.major ? Focus.caption : .system(size: 11))
                    .tracking(tick.major ? 0.5 : 0)
                    .foregroundColor(tick.major ? Focus.text3 : Focus.text3.opacity(0.8))
                    .fixedSize()
                    .offset(x: x, y: 12)
                if tick.major, x > 1 {
                    Rectangle().fill(Focus.lineStrong).frame(width: 1, height: 6).offset(x: x, y: 32)
                }
            }
            Text("Today")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundColor(.white)
                .padding(.horizontal, 6)
                .frame(height: 17)
                .background(RoundedRectangle(cornerRadius: 4).fill(Focus.live))
                .fixedSize()
                .offset(x: Self.x(Date(), in: range, width: width) - 19, y: 10)
        }
        .frame(width: width, height: 38, alignment: .topLeading)
    }

    private var emptyRow: some View {
        HStack(alignment: .center, spacing: 12) {
            Text("No milestones yet").font(Focus.meta).foregroundColor(Focus.text3).fixedSize()
            FlowRow(spacing: 6) {
                ForEach(empty) { roadmap in
                    Button { model.milestoneEditor = MilestoneEditRequest(projectId: roadmap.project.id) } label: {
                        HStack(spacing: 5) {
                            Text(roadmap.project.name)
                            Image(systemName: "plus").font(.system(size: 9, weight: .bold))
                        }
                        .font(.system(size: 12.5))
                        .foregroundColor(Focus.text2)
                        .padding(.horizontal, 9)
                        .frame(height: 24)
                        .background(RoundedRectangle(cornerRadius: Focus.radiusTag)
                            .strokeBorder(Focus.lineStrong, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Add a milestone to \(roadmap.project.name)")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .overlay(alignment: .bottom) { FocusDivider() }
    }

    private var legend: some View {
        HStack(spacing: 18) {
            legendItem(MilestoneDiamond(color: Color(hex: MilestoneRules.palette[0]), size: 8, halo: true), "Next up")
            legendItem(MilestoneDiamond(color: Color(hex: MilestoneRules.palette[1]), size: 8, reached: true), "Reached")
            legendItem(MilestoneDiamond(color: Color(hex: MilestoneRules.palette[2]), size: 8, overdue: true), "Overdue")
            HStack(spacing: 6) {
                Capsule().fill(Color(hex: MilestoneRules.palette[1])).frame(width: 18, height: 3)
                Text("The line into a milestone takes its color").font(Focus.meta).foregroundColor(Focus.text3)
            }
            Spacer(minLength: 8)
            Text("Drag a diamond to change its date").font(Focus.meta).foregroundColor(Focus.text3)
        }
        .padding(.horizontal, 18)
        .frame(height: 38)
    }

    private func legendItem(_ diamond: MilestoneDiamond, _ text: String) -> some View {
        HStack(spacing: 6) { diamond; Text(text).font(Focus.meta).foregroundColor(Focus.text3) }
    }

    struct Tick {
        let date: Date
        let label: String
        let major: Bool
    }

    struct Range {
        let start: Date
        let end: Date
        let ticks: [Tick]
    }

    /// A little before today to `spanMonths` ahead; months on the ruler (and weeks at one month)
    static func range(spanMonths: Int, today: Date = Date(), calendar: Calendar = .current) -> Range {
        let days = spanMonths <= 1 ? 35 : spanMonths <= 3 ? 91 : spanMonths <= 6 ? 182 : 365
        let todayStart = calendar.startOfDay(for: today)
        let start = calendar.date(byAdding: .day, value: -max(5, min(30, days / 8)), to: todayStart) ?? todayStart
        let end = calendar.date(byAdding: .day, value: days, to: start) ?? start.addingTimeInterval(Double(days) * 86_400)
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        var ticks: [Tick] = []
        var day = start
        while day < end {
            let comps = calendar.dateComponents([.day, .month, .weekday], from: day)
            let isFirst = day == start
            if comps.day == 1 || isFirst {
                f.dateFormat = comps.month == 1 || isFirst ? "MMM yyyy" : "MMM"
                // Skip the leading label when a month starts right after it
                let monthSoon = (1...max(1, days / 10)).contains { calendar.component(.day, from: calendar.date(byAdding: .day, value: $0, to: day) ?? day) == 1 }
                if !(isFirst && comps.day != 1 && monthSoon) {
                    ticks.append(Tick(date: day, label: f.string(from: day).uppercased(), major: true))
                }
            } else if spanMonths <= 1, comps.weekday == 2, (comps.day ?? 0) > 4 {
                f.dateFormat = "MMM d"
                ticks.append(Tick(date: day, label: f.string(from: day), major: false))
            }
            day = calendar.date(byAdding: .day, value: 1, to: day) ?? end
        }
        return Range(start: start, end: end, ticks: ticks)
    }

    static func x(_ date: Date, in range: Range, width: CGFloat) -> CGFloat {
        let total = range.end.timeIntervalSince(range.start)
        guard total > 0 else { return 0 }
        return CGFloat(date.timeIntervalSince(range.start) / total) * width
    }
}

private struct RoadmapLane: View {
    @EnvironmentObject private var store: TaskStore
    @EnvironmentObject private var model: TasksViewModel
    let roadmap: ProjectRoadmap
    let range: RoadmapTimeline.Range
    let labelWidth: CGFloat

    /// The diamond being dragged along the lane and how far
    @State private var dragging: (id: UUID, dx: CGFloat)?

    private static let lineY: CGFloat = 46

    /// The day a drag of `dx` points from `date` lands on, inside the timeline
    private func draggedDate(_ date: Date, dx: CGFloat, width: CGFloat) -> Date {
        guard width > 0 else { return date }
        let seconds = Double(dx / width) * range.end.timeIntervalSince(range.start)
        let calendar = Calendar.current
        let day = calendar.startOfDay(for: date.addingTimeInterval(seconds + 12 * 3600))
        let lastDay = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: range.end)) ?? range.end
        return min(max(day, calendar.startOfDay(for: range.start)), lastDay)
    }

    var body: some View {
        let project = roadmap.project
        HStack(spacing: 0) {
            Button { model.showRoadmap(of: project.id) } label: {
                HStack(spacing: 10) {
                    FocusProjectTile(name: project.name, colorHex: project.colorHex, size: 24, icon: project.icon)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(project.name).font(Focus.rowStrong).foregroundColor(Focus.text).lineLimit(1)
                        Text(statusLine).font(.system(size: 12)).foregroundColor(statusColor).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.leading, 18)
                .padding(.trailing, 10)
                .frame(width: labelWidth, height: RoadmapTimeline.laneHeight, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Open \(project.name)'s roadmap")
            GeometryReader { geo in track(width: geo.size.width) }
                .padding(.trailing, 28)
        }
    }

    private var statusLine: String {
        let total = roadmap.reached.count + roadmap.open.count
        var line = "\(roadmap.reached.count) of \(total) reached"
        let overdue = roadmap.upcoming.filter { $0.health == .overdue }.count
        if overdue > 0 { line += " · \(overdue) overdue" }
        if !roadmap.undated.isEmpty { line += " · \(roadmap.undated.count) need\(roadmap.undated.count == 1 ? "s" : "") a date" }
        return line
    }

    private var statusColor: Color {
        if roadmap.upcoming.contains(where: { $0.health == .overdue }) { return Focus.risk }
        if !roadmap.undated.isEmpty { return Focus.progress }
        return Focus.text3
    }

    /// Dated milestones (reached ones too), in date order, with the date each sits on
    private var points: [(summary: MilestoneSummary, date: Date)] {
        (roadmap.reached + roadmap.upcoming)
            .compactMap { s in (s.milestone.targetDate ?? s.milestone.reachedAt).map { (s, $0) } }
            .sorted { $0.date < $1.date }
    }

    @ViewBuilder
    private func track(width: CGFloat) -> some View {
        let todayX = RoadmapTimeline.x(Date(), in: range, width: width)
        let nextUp = roadmap.nextUp?.id
        let shown: [(summary: MilestoneSummary, x: CGFloat, date: Date)] = points.map { p in
            let dx = dragging?.id == p.summary.id ? dragging?.dx ?? 0 : 0
            let date = dx == 0 ? p.date : draggedDate(p.date, dx: dx, width: width)
            return (p.summary, RoadmapTimeline.x(date, in: range, width: width), date)
        }
        let later = points.filter { $0.date >= range.end }.count
        ZStack(alignment: .topLeading) {
            Rectangle().fill(Focus.live.opacity(0.45)).frame(width: 1.5, height: RoadmapTimeline.laneHeight).offset(x: todayX)
            // The line: into each milestone in its color, from the one before (the first from today)
            ForEach(Array(shown.enumerated()), id: \.element.summary.id) { i, point in
                let from: CGFloat? = i > 0 ? shown[i - 1].x : (point.summary.milestone.isReached || point.x <= todayX ? nil : todayX)
                if let from, point.x > from {
                    Capsule()
                        .fill(point.summary.milestone.color.opacity(point.summary.milestone.isReached ? 0.45 : 1))
                        .frame(width: point.x - from, height: 3)
                        .offset(x: from, y: Self.lineY - 1.5)
                }
            }
            if let first = shown.first, !first.summary.milestone.isReached, first.x > todayX {
                Circle().strokeBorder(first.summary.milestone.color, lineWidth: 2).background(Circle().fill(Focus.raised))
                    .frame(width: 9, height: 9).offset(x: todayX - 4.5, y: Self.lineY - 4.5)
            }
            ForEach(Array(shown.enumerated()), id: \.element.summary.id) { i, point in
                let m = point.summary.milestone
                let movable = !m.isReached
                let dx = dragging?.id == m.id ? dragging?.dx ?? 0 : 0
                let isNextUp = m.id == nextUp
                MilestoneDiamond.of(point.summary, nextUp: isNextUp, size: 12)
                    .scaleEffect(dx == 0 ? 1 : 1.25)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
                    .offset(x: point.x - 14, y: Self.lineY - 14)
                    .gesture(movable ? DragGesture(minimumDistance: 2)
                        .onChanged { value in dragging = (m.id, value.translation.width) }
                        .onEnded { value in
                            let original = points.first { $0.summary.id == m.id }?.date ?? point.date
                            let day = draggedDate(original, dx: value.translation.width, width: width)
                            dragging = nil
                            if !Calendar.current.isDate(day, inSameDayAs: original) {
                                store.moveMilestoneDate(m.id, in: roadmap.project.id, to: day)
                            }
                        } : nil)
                    .modifier(OpenHandCursor(enabled: movable))
                    .help(movable ? "\(m.title) · drag to change its date" : m.title)
                    .contextMenu { MilestoneActions(milestone: m, projectId: roadmap.project.id) }
                labels(point, next: i + 1 < shown.count ? shown[i + 1].x : nil, width: width, isNextUp: isNextUp, dragging: dx != 0)
            }
            if later > 0 {
                Text("+\(later) later")
                    .font(Focus.meta)
                    .foregroundColor(Focus.text3)
                    .padding(.horizontal, 6)
                    .background(Focus.raised)
                    .fixedSize()
                    .frame(width: width, alignment: .trailing)
                    .offset(y: Self.lineY - 8)
            }
            if points.isEmpty {
                Text(roadmap.undated.isEmpty ? "Nothing dated" : "Set dates to put \(roadmap.undated.count == 1 ? "it" : "them") on the timeline")
                    .font(Focus.meta)
                    .foregroundColor(Focus.text3)
                    .fixedSize()
                    .offset(x: max(todayX + 16, 24), y: Self.lineY - 8)
            }
        }
        .frame(width: width, height: RoadmapTimeline.laneHeight, alignment: .topLeading)
        .clipped()
    }

    /// The name above the line and the date below it, from the diamond toward the next one
    @ViewBuilder
    private func labels(_ point: (summary: MilestoneSummary, x: CGFloat, date: Date), next: CGFloat?, width: CGFloat,
                        isNextUp: Bool, dragging: Bool) -> some View {
        let m = point.summary.milestone
        let overdue = point.summary.health == .overdue
        let room = (next ?? width + 8) - point.x - 6
        let trailing = next == nil && room < 90
        let labelWidth = trailing ? min(220, max(60, point.x)) : min(240, max(36, room))
        let x = trailing ? point.x + 8 - labelWidth : point.x - 8
        let dateText = m.isReached
            ? "reached \(m.reachedAt.map(RoadmapFormat.day) ?? "")"
            : RoadmapFormat.day(point.date) + (isNextUp || overdue || dragging ? " · \(RoadmapFormat.shortCountdown(point.date))" : "")
        Group {
            Text(m.title)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundColor(m.isReached ? Focus.text3 : Focus.text)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(width: labelWidth, alignment: trailing ? .trailing : .leading)
                .offset(x: x, y: Self.lineY - 34)
            Text(dateText)
                .font(.system(size: 11.5, weight: isNextUp || dragging ? .semibold : .regular))
                .foregroundColor(dragging ? Focus.liveText : overdue ? Focus.risk : m.isReached ? Focus.text3 : m.textColor)
                .lineLimit(1)
                .frame(width: labelWidth, alignment: trailing ? .trailing : .leading)
                .offset(x: x, y: Self.lineY + 15)
        }
        .allowsHitTesting(false)
    }
}

// MARK: - The milestone sheet

/// New milestone or Edit milestone: name, "done when", the date (required), its color and, for a
/// new one, a label whose tasks join it.
struct MilestoneEditorSheet: View {
    @EnvironmentObject private var store: TaskStore
    @Environment(\.dismiss) private var dismiss
    let request: MilestoneEditRequest

    @State private var title = ""
    @State private var doneWhen = ""
    @State private var date: Date?
    /// Picked by hand; nil follows the suggestion for the date
    @State private var pickedColor: UInt32?
    @State private var labelId: UUID?
    @FocusState private var titleFocused: Bool

    private var existing: Milestone? { request.milestoneId.flatMap { store.milestone($0, in: request.projectId) } }

    /// The project's other milestones
    private var others: [Milestone] { store.milestones(of: request.projectId).filter { $0.id != request.milestoneId } }

    private var color: UInt32 {
        pickedColor ?? existing?.colorHex ?? MilestoneRules.freshColor(for: date, among: others)
    }

    private var canSave: Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && (date != nil || existing?.isReached == true)
    }

    var body: some View {
        let project = store.project(request.projectId)
        VStack(alignment: .leading, spacing: 0) {
            if let project {
                HStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 3).fill(Color(hex: project.colorHex)).frame(width: 8, height: 8)
                    Text(project.name).font(Focus.meta).foregroundColor(Focus.text3)
                }
                .padding(.bottom, 6)
            }
            Text(existing == nil ? "New milestone" : "Edit milestone")
                .font(Focus.pageTitle)
                .foregroundColor(Focus.text)
                .padding(.bottom, 18)

            FocusLabeled(label: "Name") {
                TextField("Checkout v2 live", text: $title)
                    .textFieldStyle(.plain)
                    .font(Focus.control)
                    .focused($titleFocused)
                    .onSubmit(save)
                    .focusField(focused: titleFocused)
                    .accessibilityLabel("Milestone name")
            }
            .padding(.bottom, 14)

            FocusLabeled(label: "Done when") {
                TextField("Guests can pay with Apple Pay", text: $doneWhen)
                    .textFieldStyle(.plain)
                    .font(Focus.control)
                    .onSubmit(save)
                    .focusField()
                    .accessibilityLabel("Done when")
            }
            .padding(.bottom, 14)

            FocusLabeled(label: "Date") {
                VStack(alignment: .leading, spacing: 8) {
                    DateField(date: date, placeholder: "Pick the day", allowsClear: false, accessibilityName: "Date") {
                        date = $0.map { Calendar.current.startOfDay(for: $0) }
                    }
                    .frame(maxWidth: 260, alignment: .leading)
                    HStack(spacing: 6) {
                        ForEach(quickDates, id: \.label) { quick in
                            let selected = date.map { Calendar.current.isDate($0, inSameDayAs: quick.date) } ?? false
                            Button(quick.label) { date = quick.date }
                                .buttonStyle(.plain)
                                .font(.system(size: 12, weight: selected ? .semibold : .regular))
                                .foregroundColor(selected ? Color(hex: color, darkenedBy: 0.2) : Focus.text2)
                                .padding(.horizontal, 8)
                                .frame(height: 24)
                                .background(RoundedRectangle(cornerRadius: Focus.radiusTag).fill(selected ? Color(hex: color).opacity(0.1) : Focus.raised))
                                .overlay(RoundedRectangle(cornerRadius: Focus.radiusTag).strokeBorder(selected ? Color(hex: color) : Focus.lineStrong, lineWidth: 1))
                        }
                    }
                    if let neighbors = neighborLine {
                        Text(neighbors).font(.system(size: 12)).foregroundColor(Focus.text3)
                    }
                }
            }
            .padding(.bottom, 14)

            FocusLabeled(label: "Color") {
                HStack(spacing: 10) {
                    ForEach(MilestoneRules.palette, id: \.self) { hex in
                        Button { pickedColor = hex } label: {
                            Circle().fill(Color(hex: hex))
                                .frame(width: 22, height: 22)
                                .padding(3)
                                .overlay(Circle().strokeBorder(hex == color ? Color(hex: hex) : .clear, lineWidth: 2))
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(hex == color ? "Color, selected" : "Color")
                    }
                }
            }
            .padding(.bottom, 14)

            if existing == nil, !labelChoices.isEmpty {
                FocusLabeled(label: "Bring in tasks") {
                    FocusPicker(
                        options: [nil] + labelChoices.map { Optional($0.label.id) },
                        selection: $labelId,
                        title: { id in
                            guard let id, let choice = labelChoices.first(where: { $0.label.id == id }) else { return "None" }
                            return "Label \(choice.label.name) · \(choice.count) open \(choice.count == 1 ? "task" : "tasks")"
                        }
                    )
                    .accessibilityLabel("Bring in tasks with a label")
                }
                .padding(.bottom, 14)
            }

            HStack {
                if let existing {
                    Button("Delete", role: .destructive) {
                        store.deleteMilestone(existing.id, in: request.projectId)
                        dismiss()
                    }
                    .buttonStyle(.focus(.ghost))
                }
                Spacer()
                Button("Cancel") { dismiss() }
                    .buttonStyle(.focus(.ghost))
                    .keyboardShortcut(.cancelAction)
                Button(existing == nil ? "Add milestone" : "Save", action: save)
                    .buttonStyle(.focus(.primary))
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canSave)
                    .help(date == nil ? "Pick the day first" : "")
            }
            .padding(.top, 6)
        }
        .padding(24)
        .frame(width: 460)
        .background(Focus.canvas)
        .focusLight()
        .onAppear {
            if let existing {
                title = existing.title
                doneWhen = existing.doneWhen
                date = existing.targetDate
            }
            titleFocused = true
        }
    }

    private var quickDates: [(label: String, date: Date)] {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        let week = cal.date(byAdding: .day, value: 7, to: today) ?? today
        let twoWeeks = cal.date(byAdding: .day, value: 14, to: today) ?? today
        let monthStart = cal.date(from: cal.dateComponents([.year, .month], from: today)) ?? today
        let endOfMonth = cal.date(byAdding: DateComponents(month: 1, day: -1), to: monthStart) ?? today
        let month = cal.date(byAdding: .month, value: 1, to: today) ?? today
        var list = [("In 1 week", week), ("In 2 weeks", twoWeeks)]
        if endOfMonth > twoWeeks || endOfMonth < week { list.append(("End of month", endOfMonth)) }
        list.append(("In a month", month))
        return list.filter { $0.1 > today }.map { (label: $0.0, date: $0.1) }
    }

    /// "Between Deploy (Dec 18) and Switch Traffic (Jan 15)"
    private var neighborLine: String? {
        guard let date else { return nil }
        let dated = others.filter { !$0.isReached }.compactMap { m in m.targetDate.map { (m, $0) } }.sorted { $0.1 < $1.1 }
        let before = dated.last { $0.1 <= date }
        let after = dated.first { $0.1 > date }
        func name(_ p: (Milestone, Date)) -> String { "\(p.0.title) (\(RoadmapFormat.day(p.1)))" }
        switch (before, after) {
        case let (b?, a?): return "Between \(name(b)) and \(name(a))"
        case let (b?, nil): return "After \(name(b))"
        case let (nil, a?): return "Before \(name(a))"
        default: return nil
        }
    }

    /// Labels on the project's open tasks that have no milestone yet, with how many
    private var labelChoices: [(label: TaskLabel, count: Int)] {
        let open = store.tasks(of: request.projectId).filter { !$0.isClosed && $0.milestoneId == nil }
        return store.labels.compactMap { label in
            let count = open.filter { $0.labelIds.contains(label.id) }.count
            return count > 0 ? (label, count) : nil
        }
    }

    private func save() {
        guard canSave else { return }
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if let existing {
            store.updateMilestone(existing.id, in: request.projectId, title: name, doneWhen: doneWhen,
                                  targetDate: date, colorHex: color)
        } else {
            store.addMilestone(to: request.projectId, title: name, doneWhen: doneWhen, targetDate: date,
                               colorHex: color, labelId: labelId)
        }
        dismiss()
    }
}

// MARK: - All projects › Principles

/// The principles every project follows: one Markdown box that fills the screen below the header.
/// Preview by default; Write (or a double-click) edits, with the same toolbar as descriptions.
struct PrinciplesView: View {
    @EnvironmentObject private var store: TaskStore

    var body: some View {
        GeometryReader { geo in
            ScrollView {
                MarkdownDescriptionSection(
                    title: "Principles",
                    text: store.workspace.principles,
                    dictationId: "workspace-principles",
                    placeholder: "The rules every project follows: how you choose work, what “done” means, what you never skip. Type @ to mention a project, milestone or task.",
                    onChange: { store.setPrinciples($0) },
                    onToggleLine: { line in
                        store.setPrinciples(MarkdownChecklist.toggling(line: line, in: store.workspace.principles))
                    },
                    onEscape: {},
                    minHeight: max(200, geo.size.height - 120)
                )
                .padding(.top, 16)
                .padding(.horizontal, 28)
                .padding(.bottom, 28)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
        }
    }
}

/// The open-hand cursor over something draggable. It pops only what it pushed, also when the
/// view goes away or stops being draggable while the pointer is on it.
struct OpenHandCursor: ViewModifier {
    let enabled: Bool
    @State private var pushed = false

    func body(content: Content) -> some View {
        content
            .onHover { inside in
                if inside, enabled, !pushed {
                    NSCursor.openHand.push()
                    pushed = true
                } else if !inside {
                    pop()
                }
            }
            .onChange(of: enabled) { if !$0 { pop() } }
            .onDisappear { pop() }
    }

    private func pop() {
        guard pushed else { return }
        NSCursor.pop()
        pushed = false
    }
}
