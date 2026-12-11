import AppKit
import SwiftUI

/// The milestone sheet: a new milestone of a project, or editing one.
struct MilestoneEditRequest: Identifiable, Equatable {
    let id = UUID()
    let projectId: UUID
    /// nil: a new one
    var milestoneId: UUID?
    /// The stage a new one starts in
    var stage: MilestoneStage = .next
}

// MARK: - Drag and drop

/// A milestone picked up on a roadmap screen
struct MilestoneDrag: Equatable {
    let projectId: UUID
    let id: UUID

    static let prefix = "flowmate-milestone:"

    /// SwiftUI says nothing when a drag is dropped outside every drop spot: once the mouse button
    /// is up (and a drop had time to run), forget the drag so the drop hints go away.
    @MainActor
    static func clearWhenReleased(_ drag: MilestoneDrag, model: TasksViewModel) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            guard model.draggingMilestone == drag else { return }
            if NSEvent.pressedMouseButtons != 0 {
                clearWhenReleased(drag, model: model)
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    if model.draggingMilestone == drag {
                        model.draggingMilestone = nil
                        model.milestoneDropKey = nil
                    }
                }
            }
        }
    }
}

/// A drop spot for milestones: a stage (Now, Next, Later), optionally just before one milestone.
/// Only the dragged milestone's own project is changed; `before` counts when it's in that project.
struct MilestoneDrop: DropDelegate {
    let store: TaskStore
    let model: TasksViewModel
    let key: String
    let stage: MilestoneStage
    var before: Milestone.ID?
    /// The project this spot belongs to; nil takes a milestone of any project
    var projectId: UUID?

    func validateDrop(info: DropInfo) -> Bool {
        guard let drag = model.draggingMilestone else { return false }
        return projectId == nil || projectId == drag.projectId
    }

    func dropEntered(info: DropInfo) { if validateDrop(info: info) { model.milestoneDropKey = key } }

    func dropExited(info: DropInfo) {
        if model.milestoneDropKey == key { model.milestoneDropKey = nil }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        validateDrop(info: info) ? DropProposal(operation: .move) : DropProposal(operation: .forbidden)
    }

    func performDrop(info: DropInfo) -> Bool {
        model.milestoneDropKey = nil
        guard let drag = model.draggingMilestone else { return false }
        model.draggingMilestone = nil
        guard projectId == nil || projectId == drag.projectId else { return false }
        let target = before.flatMap { store.milestone($0, in: drag.projectId) }?.id
        withAnimation(Focus.hoverAnimation) {
            store.placeMilestone(drag.id, in: drag.projectId, stage: stage, before: target)
        }
        return true
    }
}

extension View {
    /// Lets a milestone be dragged to another stage or place
    func milestoneDraggable(_ milestone: Milestone, projectId: UUID, model: TasksViewModel) -> some View {
        onDrag {
            let drag = MilestoneDrag(projectId: projectId, id: milestone.id)
            model.draggingMilestone = drag
            MilestoneDrag.clearWhenReleased(drag, model: model)
            return NSItemProvider(object: (MilestoneDrag.prefix + milestone.id.uuidString) as NSString)
        }
    }

    /// A drop spot; shows a line above the view while a milestone hovers it
    func milestoneDropSpot(_ drop: MilestoneDrop, lineAbove: Bool = true) -> some View {
        onDrop(of: [.plainText], delegate: drop)
            .overlay(alignment: .top) {
                if lineAbove, drop.model.milestoneDropKey == drop.key {
                    Capsule().fill(Focus.live).frame(height: 2).offset(y: -5)
                }
            }
    }
}

// MARK: - Small parts

/// The roadmap's diamond: filled for Now and reached, outlined for Next and Later.
struct MilestoneDiamond: View {
    let color: Color
    var filled = true
    var size: CGFloat = 10
    /// A white gap and a ring around it (Now on the timeline)
    var ringed = false

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.18)
            .fill(filled ? color : Focus.raised)
            .overlay(RoundedRectangle(cornerRadius: size * 0.18).strokeBorder(filled ? .clear : Focus.text3, lineWidth: 1.5))
            .frame(width: size, height: size)
            .rotationEffect(.degrees(45))
            .background {
                if ringed {
                    RoundedRectangle(cornerRadius: size * 0.3)
                        .strokeBorder(color, lineWidth: 1.5)
                        .frame(width: size + 7, height: size + 7)
                        .rotationEffect(.degrees(45))
                }
            }
            .frame(width: size * 1.5, height: size * 1.5)
            .accessibilityHidden(true)
    }

    static func of(_ milestone: Milestone, projectColor: Color) -> MilestoneDiamond {
        if milestone.isReached { return MilestoneDiamond(color: Focus.done) }
        switch milestone.stage {
        case .now: return MilestoneDiamond(color: projectColor)
        case .next, .later: return MilestoneDiamond(color: Focus.text3, filled: false)
        }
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

/// A progress bar in the project's color
struct MilestoneProgressBar: View {
    let fraction: Double
    let color: Color
    var height: CGFloat = 6

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Focus.ringTrack)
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

    /// "9 days left", "Due today", "3 days late"
    static func countdown(_ target: Date, today: Date = Date(), calendar: Calendar = .current) -> String {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: today), to: calendar.startOfDay(for: target)).day ?? 0
        switch days {
        case 0: return "Due today"
        case 1: return "1 day left"
        case 2...: return "\(days) days left"
        case -1: return "1 day late"
        default: return "\(-days) days late"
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
            Divider()
            ForEach(MilestoneStage.allCases.filter { $0 != milestone.stage }) { stage in
                Button("Move to \(stage.title)") { store.setMilestoneStage(milestone.id, in: projectId, stage) }
            }
            if milestone.stage != .now {
                Button("Move up") { store.moveMilestone(milestone.id, in: projectId, by: -1) }
                Button("Move down") { store.moveMilestone(milestone.id, in: projectId, by: 1) }
            }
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

/// A project › Roadmap: reached milestones in a quiet line each, the Now card with its tasks,
/// Next in order, and Later as chips.
struct ProjectRoadmapView: View {
    @EnvironmentObject private var store: TaskStore
    @EnvironmentObject private var model: TasksViewModel
    let projectId: UUID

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
            let color = Color(hex: roadmap.project.colorHex)
            if roadmap.isEmpty {
                FocusEmptyState(
                    systemImage: "flag",
                    title: "No roadmap yet",
                    message: "Add the next thing this project should reach: a name, a “done when” line and, only if it's real, a date. Line up a few more in Next and park ideas in Later.",
                    actionTitle: "Add milestone",
                    action: { model.milestoneEditor = MilestoneEditRequest(projectId: projectId, stage: .now) }
                ) { EmptyView() }
                    .padding(20)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .focusPanel()
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(roadmap.reached) { summary in
                        ReachedMilestoneRow(summary: summary)
                            .milestoneDraggable(summary.milestone, projectId: projectId, model: model)
                    }
                    Group {
                        if let now = roadmap.now {
                            NowMilestoneCard(summary: now, color: color)
                        } else {
                            NoNowRow(projectId: projectId, hasNext: !roadmap.next.isEmpty)
                        }
                    }
                    .overlay {
                        if model.milestoneDropKey == "now-\(projectId)" {
                            RoundedRectangle(cornerRadius: Focus.radiusPanel).strokeBorder(Focus.live, lineWidth: 2)
                        }
                    }
                    .onDrop(of: [.plainText], delegate: drop("now-\(projectId)", .now))
                    ForEach(roadmap.next) { summary in
                        NextMilestoneRow(summary: summary)
                            .milestoneDraggable(summary.milestone, projectId: projectId, model: model)
                            .milestoneDropSpot(drop("next-\(summary.id)", .next, before: summary.id))
                    }
                    if model.draggingMilestone?.projectId == projectId {
                        Text(roadmap.next.isEmpty ? "Drop here to move it to Next" : "Drop here to put it last in Next")
                            .font(Focus.meta)
                            .foregroundColor(model.milestoneDropKey == "next-end-\(projectId)" ? Focus.liveText : Focus.text3)
                            .frame(maxWidth: .infinity, minHeight: 40)
                            .background(RoundedRectangle(cornerRadius: Focus.radiusCard)
                                .strokeBorder(model.milestoneDropKey == "next-end-\(projectId)" ? Focus.live : Focus.lineStrong,
                                              style: StrokeStyle(lineWidth: 1, dash: [5, 4])))
                            .onDrop(of: [.plainText], delegate: drop("next-end-\(projectId)", .next))
                    }
                    LaterMilestonesRow(projectId: projectId, later: roadmap.later)
                        .overlay {
                            if model.milestoneDropKey == "later-\(projectId)" {
                                RoundedRectangle(cornerRadius: Focus.radiusCard).strokeBorder(Focus.live, lineWidth: 2)
                            }
                        }
                        .onDrop(of: [.plainText], delegate: drop("later-\(projectId)", .later))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

extension ProjectRoadmapView {
    fileprivate func drop(_ key: String, _ stage: MilestoneStage, before: UUID? = nil) -> MilestoneDrop {
        MilestoneDrop(store: store, model: model, key: key, stage: stage, before: before, projectId: projectId)
    }
}

private struct ReachedMilestoneRow: View {
    let summary: MilestoneSummary

    var body: some View {
        let m = summary.milestone
        HStack(spacing: 10) {
            MilestoneDiamond(color: Focus.done, size: 9)
            Text(m.title).font(Focus.rowStrong).foregroundColor(Focus.text2)
            Text("reached \(m.reachedAt.map(RoadmapFormat.day) ?? "")" + (summary.total > 0 ? " · \(summary.total) tasks" : ""))
                .font(Focus.meta).foregroundColor(Focus.text3)
            Spacer(minLength: 8)
            MilestoneMenuButton(milestone: m, projectId: summary.projectId)
        }
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .frame(height: 38)
        .background(RoundedRectangle(cornerRadius: Focus.radiusCard).fill(Focus.sidebar))
        .contextMenu { MilestoneActions(milestone: m, projectId: summary.projectId) }
    }
}

private struct NowMilestoneCard: View {
    @EnvironmentObject private var store: TaskStore
    @EnvironmentObject private var model: TasksViewModel
    let summary: MilestoneSummary
    let color: Color

    @State private var newTask = ""
    @State private var showingDone = false
    @FocusState private var adding: Bool

    var body: some View {
        let m = summary.milestone
        let tasks = store.tasks(ofMilestone: m.id, in: summary.projectId)
        let open = tasks.filter { !$0.isClosed }
        let done = tasks.filter(\.isDone)
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                MilestoneDiamond(color: color, size: 11)
                Text("NOW").font(Focus.caption).tracking(0.5).foregroundColor(Focus.liveText)
                Text(m.title).font(Focus.header).foregroundColor(Focus.text).lineLimit(1).layoutPriority(1)
                Spacer(minLength: 8)
                if let target = m.targetDate {
                    Text("Target \(RoadmapFormat.day(target)) · \(RoadmapFormat.countdown(target))")
                        .font(Focus.meta).foregroundColor(Focus.text3).lineLimit(1)
                }
                MilestoneHealthChip(health: summary.health)
                MilestoneMenuButton(milestone: m, projectId: summary.projectId)
            }
            if !m.doneWhen.isEmpty {
                (Text("Done when · ").foregroundColor(Focus.text3) + Text(m.doneWhen).foregroundColor(Focus.text2))
                    .font(Focus.meta)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 10) {
                MilestoneProgressBar(fraction: summary.fraction, color: color)
                Text(summary.progressLabel).font(Focus.meta.weight(.semibold)).foregroundColor(Focus.text).fixedSize()
            }
            VStack(spacing: 0) {
                ForEach(open) { MilestoneTaskRow(task: $0) }
                if showingDone { ForEach(done) { MilestoneTaskRow(task: $0) } }
                HStack(spacing: 8) {
                    Image(systemName: "plus").font(.system(size: 11, weight: .semibold)).foregroundColor(Focus.text3)
                    TextField("Add a task to this milestone", text: $newTask)
                        .textFieldStyle(.plain)
                        .font(Focus.row)
                        .focused($adding)
                        .onSubmit { add(to: m) }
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
            HStack(spacing: 8) {
                Button("Mark reached") { store.reachMilestone(m.id, in: summary.projectId) }
                    .buttonStyle(.focus())
                    .help("The first Next milestone becomes Now")
                Button("Edit…") { model.milestoneEditor = MilestoneEditRequest(projectId: summary.projectId, milestoneId: m.id) }
                    .buttonStyle(.focus(.ghost))
            }
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: Focus.radiusPanel).fill(Focus.raised))
        .overlay(RoundedRectangle(cornerRadius: Focus.radiusPanel).strokeBorder(color.opacity(0.7), lineWidth: 1.5))
    }

    private func add(to milestone: Milestone) {
        let title = newTask
        store.undoGroup("Add task") {
            if let id = store.addTask(title: title, projectId: summary.projectId) {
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

private struct NoNowRow: View {
    @EnvironmentObject private var model: TasksViewModel
    let projectId: UUID
    let hasNext: Bool

    var body: some View {
        HStack(spacing: 10) {
            Text(hasNext ? "Nothing in Now. Pick the next milestone with ⋯ › Move to Now, or add one." : "Nothing in Now. Add what this project works toward next.")
                .font(Focus.meta).foregroundColor(Focus.text2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button("Add milestone") { model.milestoneEditor = MilestoneEditRequest(projectId: projectId, stage: .now) }
                .buttonStyle(.focus())
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: Focus.radiusPanel).strokeBorder(Focus.lineStrong, style: StrokeStyle(lineWidth: 1, dash: [5, 4])))
    }
}

private struct NextMilestoneRow: View {
    @EnvironmentObject private var model: TasksViewModel
    let summary: MilestoneSummary

    var body: some View {
        let m = summary.milestone
        HStack(spacing: 12) {
            MilestoneDiamond(color: Focus.text3, filled: false, size: 10)
            Text("NEXT").font(Focus.caption).tracking(0.5).foregroundColor(Focus.text3).frame(width: 38, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(m.title).font(Focus.rowStrong).foregroundColor(Focus.text).lineLimit(1).layoutPriority(1)
                if !m.doneWhen.isEmpty {
                    Text("Done when · \(m.doneWhen)").font(Focus.meta).foregroundColor(Focus.text3).lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            Text(summary.total == 0 ? "No tasks" : "\(summary.total) \(summary.total == 1 ? "task" : "tasks")")
                .font(Focus.meta).foregroundColor(Focus.text2).lineLimit(1).fixedSize()
            Text(m.targetDate.map(RoadmapFormat.day) ?? "No date")
                .font(Focus.meta).foregroundColor(m.targetDate == nil ? Focus.text3 : Focus.text2)
                .frame(width: 64, alignment: .trailing)
            if summary.health == .overdue { MilestoneHealthChip(health: .overdue) }
            MilestoneMenuButton(milestone: m, projectId: summary.projectId)
        }
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .padding(.vertical, 10)
        .focusPanel(radius: Focus.radiusCard)
        .contentShape(Rectangle())
        .onTapGesture { model.milestoneEditor = MilestoneEditRequest(projectId: summary.projectId, milestoneId: m.id) }
        .contextMenu { MilestoneActions(milestone: m, projectId: summary.projectId) }
    }
}

private struct LaterMilestonesRow: View {
    @EnvironmentObject private var model: TasksViewModel
    let projectId: UUID
    let later: [MilestoneSummary]

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Text("LATER").font(Focus.caption).tracking(0.5).foregroundColor(Focus.text3)
                .frame(width: 48, height: 24, alignment: .leading)
            FlowRow(spacing: 8) {
            ForEach(later) { summary in
                Button { model.milestoneEditor = MilestoneEditRequest(projectId: projectId, milestoneId: summary.id) } label: {
                    Text(summary.milestone.title)
                        .font(.system(size: 12.5))
                        .foregroundColor(Focus.text2)
                        .lineLimit(1)
                        .frame(maxWidth: 260)
                        .padding(.horizontal, 9)
                        .frame(height: 24)
                        .background(RoundedRectangle(cornerRadius: Focus.radiusTag).fill(Focus.neutralTint.fill))
                        .overlay(RoundedRectangle(cornerRadius: Focus.radiusTag).strokeBorder(Focus.neutralTint.border, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .contextMenu { MilestoneActions(milestone: summary.milestone, projectId: projectId) }
                .milestoneDraggable(summary.milestone, projectId: projectId, model: model)
            }
            Button { model.milestoneEditor = MilestoneEditRequest(projectId: projectId, stage: .later) } label: {
                Label("Idea", systemImage: "plus").font(Focus.meta)
            }
            .buttonStyle(.focus(.ghost, compact: true))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: Focus.radiusCard).strokeBorder(Focus.lineStrong, style: StrokeStyle(lineWidth: 1, dash: [5, 4])))
    }
}

// MARK: - All projects › Roadmap

/// Every active project's roadmap on a timeline of the next six months.
struct RoadmapsOverview: View {
    @EnvironmentObject private var store: TaskStore
    @EnvironmentObject private var model: TasksViewModel

    var body: some View {
        let roadmaps = store.roadmaps()
        VStack(alignment: .leading, spacing: 14) {
            summaryChips(roadmaps)
            RoadmapTimeline(roadmaps: roadmaps)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func summaryChips(_ roadmaps: [ProjectRoadmap]) -> some View {
        let nows = roadmaps.compactMap(\.now)
        let atRisk = nows.filter { $0.health == .atRisk }
        let overdue = roadmaps.flatMap(\.open).filter { $0.health == .overdue }
        let without = roadmaps.filter { $0.now == nil }
        return HStack(spacing: 8) {
            FocusTag(text: "\(nows.count) \(nows.count == 1 ? "milestone" : "milestones") in Now")
            if !overdue.isEmpty { FocusTag(text: "\(overdue.count) overdue", systemImage: "exclamationmark.circle", risk: true) }
            if let first = atRisk.first {
                FocusTag(text: atRisk.count == 1 ? "At risk · \(first.milestone.title)" : "\(atRisk.count) at risk", systemImage: "exclamationmark.triangle")
            }
            if !without.isEmpty {
                FocusTag(text: without.count == 1 ? "\(without[0].project.name) has nothing in Now" : "\(without.count) projects with nothing in Now")
            }
        }
    }
}

/// Six months from the start of this month: a lane per project with its dated milestones, a
/// bar from today to the Now milestone that fills as its tasks get done, and a today line.
private struct RoadmapTimeline: View {
    @EnvironmentObject private var model: TasksViewModel
    let roadmaps: [ProjectRoadmap]

    private static let labelWidth: CGFloat = 230
    private static let laneHeight: CGFloat = 66

    var body: some View {
        let range = Self.range()
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                FocusCaption(text: "Project · Now").frame(width: Self.labelWidth, alignment: .leading).padding(.leading, 16)
                GeometryReader { geo in
                    ZStack(alignment: .topLeading) {
                        ForEach(range.months, id: \.self) { month in
                            let x = Self.x(month, in: range, width: geo.size.width)
                            Text(Self.monthLabel(month, first: month == range.months.first))
                                .font(Focus.caption).tracking(0.5).foregroundColor(Focus.text3)
                                .padding(.leading, 6)
                                .frame(height: 36)
                                .overlay(alignment: .leading) { Rectangle().fill(Focus.hairline).frame(width: 1) }
                                .offset(x: x)
                        }
                        Text("Today")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 5)
                            .frame(height: 16)
                            .background(RoundedRectangle(cornerRadius: 4).fill(Focus.live))
                            .offset(x: Self.x(Date(), in: range, width: geo.size.width) - 2, y: 2)
                    }
                }
                .frame(height: 36)
                .padding(.trailing, 16)
            }
            .overlay(alignment: .bottom) { FocusDivider() }
            ForEach(roadmaps) { roadmap in
                RoadmapLane(roadmap: roadmap, range: range, labelWidth: Self.labelWidth)
                    .frame(height: Self.laneHeight)
                    .overlay(alignment: .bottom) { FocusDivider() }
            }
            HStack(spacing: 18) {
                legend(MilestoneDiamond(color: Focus.done, size: 8), "Reached")
                legend(MilestoneDiamond(color: Focus.text, size: 8), "Now · the bar fills with tasks done")
                legend(MilestoneDiamond(color: Focus.text3, filled: false, size: 8), "Next")
                Spacer()
            }
            .padding(.horizontal, 16)
            .frame(height: 36)
        }
        .focusPanel()
    }

    private func legend(_ diamond: MilestoneDiamond, _ text: String) -> some View {
        HStack(spacing: 6) { diamond; Text(text).font(Focus.meta).foregroundColor(Focus.text3) }
    }

    struct Range {
        let start: Date
        let end: Date
        let months: [Date]
    }

    static func range(today: Date = Date(), calendar: Calendar = .current) -> Range {
        let start = calendar.date(from: calendar.dateComponents([.year, .month], from: today)) ?? today
        let months = (0..<6).compactMap { calendar.date(byAdding: .month, value: $0, to: start) }
        let end = calendar.date(byAdding: .month, value: 6, to: start) ?? start.addingTimeInterval(182 * 86_400)
        return Range(start: start, end: end, months: months)
    }

    static func x(_ date: Date, in range: Range, width: CGFloat) -> CGFloat {
        let total = range.end.timeIntervalSince(range.start)
        guard total > 0 else { return 0 }
        return CGFloat(date.timeIntervalSince(range.start) / total) * width
    }

    static func monthLabel(_ date: Date, first: Bool) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        let calendar = Calendar.current
        let showYear = calendar.component(.month, from: date) == 1 || first
        f.dateFormat = showYear ? "MMM yyyy" : "MMM"
        return f.string(from: date)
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

    /// The day a drag of `dx` points from `date` lands on, inside the six months
    private func draggedDate(_ date: Date, dx: CGFloat, width: CGFloat) -> Date {
        guard width > 0 else { return date }
        let seconds = Double(dx / width) * range.end.timeIntervalSince(range.start)
        let calendar = Calendar.current
        // Nearest day, kept inside the chart: from its first day to the day before it ends
        let day = calendar.startOfDay(for: date.addingTimeInterval(seconds + 12 * 3600))
        let lastDay = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: range.end)) ?? range.end
        return min(max(day, calendar.startOfDay(for: range.start)), lastDay)
    }

    var body: some View {
        let project = roadmap.project
        let color = Color(hex: project.colorHex)
        HStack(spacing: 0) {
            Button { model.showRoadmap(of: project.id) } label: {
                HStack(alignment: .top, spacing: 10) {
                    FocusProjectTile(name: project.name, colorHex: project.colorHex, size: 22, icon: project.icon)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(project.name).font(Focus.rowStrong).foregroundColor(Focus.text).lineLimit(1)
                        Text(nowLine).font(.system(size: 12)).foregroundColor(nowColor).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.leading, 16)
                .padding(.trailing, 10)
                .frame(width: labelWidth, height: 66, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Open \(project.name)'s roadmap")
            GeometryReader { geo in
                track(width: geo.size.width, color: color)
            }
            .padding(.trailing, 16)
        }
    }

    private var nowLine: String {
        guard let now = roadmap.now else { return roadmap.isEmpty ? "No milestones yet" : "Nothing in Now" }
        return "Now: \(now.milestone.title) · \(now.done)/\(now.total)"
    }

    private var nowColor: Color {
        switch roadmap.now?.health {
        case .overdue?: return Focus.risk
        case .atRisk?: return Focus.progress
        default: return Focus.text3
        }
    }

    /// The milestones the lane draws: dated (or reached) ones inside the six months
    private var points: [(summary: MilestoneSummary, date: Date)] {
        (roadmap.reached + roadmap.open).compactMap { s in
            guard let date = s.milestone.reachedAt ?? s.milestone.targetDate, s.milestone.stage != .later || s.milestone.isReached else { return nil }
            return date >= range.start && date < range.end ? (s, date) : nil
        }
    }

    @ViewBuilder
    private func track(width: CGFloat, color: Color) -> some View {
        let todayX = RoadmapTimeline.x(Date(), in: range, width: width)
        let points = points
        ZStack(alignment: .topLeading) {
            ForEach(range.months, id: \.self) { month in
                Rectangle().fill(Focus.hairline.opacity(0.6)).frame(width: 1, height: 66)
                    .offset(x: RoadmapTimeline.x(month, in: range, width: width))
            }
            Rectangle().fill(Focus.hairline).frame(width: width, height: 1).offset(y: 26)
            if let now = roadmap.now, let target = now.milestone.targetDate {
                let x = RoadmapTimeline.x(min(target, range.end), in: range, width: width)
                if x > todayX {
                    ZStack(alignment: .leading) {
                        Capsule().fill(color.opacity(0.22))
                        Capsule().fill(color).frame(width: (x - todayX) * now.fraction)
                    }
                    .frame(width: x - todayX, height: 5)
                    .offset(x: todayX, y: 24)
                }
            }
            Rectangle().fill(Focus.live.opacity(0.55)).frame(width: 1.5, height: 66).offset(x: todayX)
            ForEach(points, id: \.summary.id) { point in
                let m = point.summary.milestone
                let isNow = !m.isReached && m.stage == .now
                let movable = !m.isReached && m.targetDate != nil
                let dx = dragging?.id == m.id ? dragging?.dx ?? 0 : 0
                let shown = dx == 0 ? point.date : draggedDate(point.date, dx: dx, width: width)
                let x = RoadmapTimeline.x(shown, in: range, width: width)
                Group {
                    if m.isReached {
                        MilestoneDiamond(color: Focus.done, size: 10)
                    } else if isNow {
                        MilestoneDiamond(color: point.summary.health == .overdue ? Focus.risk : color, size: 10, ringed: true)
                    } else {
                        MilestoneDiamond(color: Focus.text3, filled: false, size: 10)
                    }
                }
                .scaleEffect(dx == 0 ? 1 : 1.3)
                .frame(width: 26, height: 26)
                .contentShape(Rectangle())
                .offset(x: x - 13, y: 14)
                .gesture(movable ? DragGesture(minimumDistance: 2)
                    .onChanged { value in dragging = (m.id, value.translation.width) }
                    .onEnded { value in
                        let day = draggedDate(point.date, dx: value.translation.width, width: width)
                        dragging = nil
                        if !Calendar.current.isDate(day, inSameDayAs: point.date) {
                            store.moveMilestoneDate(m.id, in: roadmap.project.id, to: day)
                        }
                    } : nil)
                .modifier(OpenHandCursor(enabled: movable))
                .help(movable ? "Drag to change the target date" : m.title)
                let alignment: Alignment = x < 90 ? .leading : (x > width - 90 ? .trailing : .center)
                Text("\(m.title) · \(m.isReached ? "reached" : RoadmapFormat.day(shown))")
                    .font(.system(size: 11.5, weight: isNow || dx != 0 ? .semibold : .regular))
                    .foregroundColor(dx != 0 ? Focus.liveText : point.summary.health == .overdue ? Focus.risk : (m.stage == .next && !m.isReached ? Focus.text3 : Focus.text))
                    .lineLimit(1)
                    .frame(width: 180, alignment: alignment)
                    .offset(x: x - (alignment == .leading ? 6 : alignment == .trailing ? 174 : 90), y: 38)
                    .allowsHitTesting(false)
            }
            if points.isEmpty {
                Text(roadmap.isEmpty ? "No milestones yet" : "No dated milestones" + (roadmap.later.isEmpty ? "" : " · \(roadmap.later.count) in Later"))
                    .font(Focus.meta)
                    .foregroundColor(Focus.text3)
                    .padding(.horizontal, 8)
                    .background(Focus.raised)
                    .offset(x: max(todayX + 16, 24), y: 18)
            }
        }
        .frame(width: width, height: 66, alignment: .topLeading)
        .clipped()
    }
}

// MARK: - The milestone sheet

/// New milestone or Edit milestone: name, "done when", Now / Next / Later, an optional target date
/// and, for a new one, a label whose tasks join it.
struct MilestoneEditorSheet: View {
    @EnvironmentObject private var store: TaskStore
    @Environment(\.dismiss) private var dismiss
    let request: MilestoneEditRequest

    @State private var title = ""
    @State private var doneWhen = ""
    @State private var stage: MilestoneStage = .next
    /// The target date; empty means no date
    @State private var date: Date?
    @State private var labelId: UUID?
    @FocusState private var titleFocused: Bool

    private var existing: Milestone? { request.milestoneId.flatMap { store.milestone($0, in: request.projectId) } }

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

            if existing?.isReached != true {
                FocusLabeled(label: "When") {
                    VStack(alignment: .leading, spacing: 6) {
                        FocusTabs(options: MilestoneStage.allCases.map { ($0, $0.title) }, selection: $stage)
                        Text(stage.hint).font(.system(size: 12)).foregroundColor(Focus.text3)
                    }
                }
                .padding(.bottom, 14)
            }

            if stage != .later || existing?.isReached == true {
                FocusLabeled(label: "Target date") {
                    DateField(date: date, placeholder: "No date", accessibilityName: "Target date") {
                        date = $0.map { Calendar.current.startOfDay(for: $0) }
                    }
                    .frame(maxWidth: 260, alignment: .leading)
                }
                .padding(.bottom, 14)
            }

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
                    .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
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
                stage = existing.stage
                date = existing.targetDate
            } else {
                stage = request.stage
            }
            titleFocused = true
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
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        let target: Date? = stage != .later ? date : nil
        if let existing {
            store.undoGroup("Edit milestone") {
                if !existing.isReached, stage != existing.stage {
                    store.setMilestoneStage(existing.id, in: request.projectId, stage)
                }
                store.updateMilestone(existing.id, in: request.projectId, title: name, doneWhen: doneWhen,
                                      targetDate: .some(existing.isReached ? date : target))
            }
        } else {
            store.addMilestone(to: request.projectId, title: name, doneWhen: doneWhen, stage: stage,
                               targetDate: target, labelId: labelId)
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
