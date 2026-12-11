import Foundation

/// A project, milestone or task mentioned in a Markdown description. It's stored as a normal
/// Markdown link with a `flowmate:` URL, so the text stays plain Markdown and sync never reads it:
/// `[@Launch](flowmate://milestone/<project id>/<milestone id>)`. The preview draws it as a chip with
/// the live name (renames show up), and a click opens it.
enum Mention: Equatable, Hashable {
    case project(UUID)
    case milestone(projectId: UUID, id: UUID)
    case task(UUID)

    static let scheme = "flowmate"

    var url: URL {
        switch self {
        case let .project(id): return URL(string: "\(Self.scheme)://project/\(id.uuidString)")!
        case let .milestone(projectId, id): return URL(string: "\(Self.scheme)://milestone/\(projectId.uuidString)/\(id.uuidString)")!
        case let .task(id): return URL(string: "\(Self.scheme)://task/\(id.uuidString)")!
        }
    }

    init?(url: URL) {
        guard url.scheme?.lowercased() == Self.scheme, let kind = url.host?.lowercased() else { return nil }
        let ids = url.pathComponents.filter { $0 != "/" }.compactMap(UUID.init(uuidString:))
        switch (kind, ids.count) {
        case ("project", 1): self = .project(ids[0])
        case ("task", 1): self = .task(ids[0])
        case ("milestone", 2): self = .milestone(projectId: ids[0], id: ids[1])
        default: return nil
        }
    }

    /// The Markdown that goes into the text: `[@Title](flowmate://…)`
    static func markdown(_ mention: Mention, title: String) -> String {
        let safe = title.replacingOccurrences(of: "[", with: "(").replacingOccurrences(of: "]", with: ")")
            .replacingOccurrences(of: "\n", with: " ")
        return "[@\(safe)](\(mention.url.absoluteString))"
    }

    /// A task's short id, as shown in chips: the first 6 characters of its id (the MCP tools accept it)
    static func shortId(_ id: UUID) -> String { String(id.uuidString.prefix(6)) }
}

/// One line of the @ suggestions
struct MentionCandidate: Identifiable, Equatable {
    let mention: Mention
    let title: String
    /// Project name (for milestones and tasks), or "Project"
    let detail: String
    let colorHex: UInt32
    var id: Mention { mention }
}

/// What a mention shows now
struct MentionInfo: Equatable {
    let title: String
    let colorHex: UInt32
    /// False when the thing was deleted; the chip then shows the saved text, dimmed
    let exists: Bool
    var isClosed = false
}

@MainActor
extension TaskStore {
    /// Projects, milestones and tasks whose name contains `query` (case and accents ignored).
    /// Names that start with it come first, then projects, milestones and open tasks before done ones.
    func mentionCandidates(_ query: String, limit: Int = 8) -> [MentionCandidate] {
        let q = query.trimmingCharacters(in: .whitespaces)
        func score(_ title: String) -> Int? {
            guard !q.isEmpty else { return 1 }
            guard let range = title.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) else { return nil }
            return range.lowerBound == title.startIndex ? 0 : 1
        }
        var scored: [(score: Int, rank: Int, candidate: MentionCandidate)] = []
        for project in projects {
            if let s = score(project.name) {
                scored.append((s, 0, MentionCandidate(mention: .project(project.id), title: project.name,
                                                      detail: "Project", colorHex: project.colorHex)))
            }
            for milestone in project.milestones {
                if let s = score(milestone.title) {
                    scored.append((s, milestone.isReached ? 3 : 1,
                                   MentionCandidate(mention: .milestone(projectId: project.id, id: milestone.id),
                                                    title: milestone.title, detail: project.name, colorHex: project.colorHex)))
                }
            }
        }
        let projectsById = Dictionary(uniqueKeysWithValues: projects.map { ($0.id, $0) })
        for task in workspace.tasks {
            guard let project = projectsById[task.projectId], let s = score(task.title) else { continue }
            scored.append((s, task.isClosed ? 4 : 2,
                           MentionCandidate(mention: .task(task.id), title: task.title,
                                            detail: project.name, colorHex: project.colorHex)))
        }
        return scored
            .sorted { ($0.score, $0.rank, $0.candidate.title.count) < ($1.score, $1.rank, $1.candidate.title.count) }
            .prefix(limit)
            .map(\.candidate)
    }

    /// The live name and color of a mention, or nil-ish info when it's gone
    func mentionInfo(_ mention: Mention, savedTitle: String) -> MentionInfo {
        switch mention {
        case let .project(id):
            guard let p = project(id) else { break }
            return MentionInfo(title: p.name, colorHex: p.colorHex, exists: true)
        case let .milestone(projectId, id):
            guard let p = project(projectId), let m = p.milestones.first(where: { $0.id == id }) else { break }
            return MentionInfo(title: m.title, colorHex: p.colorHex, exists: true, isClosed: m.isReached)
        case let .task(id):
            guard let t = task(id) else { break }
            return MentionInfo(title: t.title, colorHex: project(t.projectId)?.colorHex ?? 0x71717A, exists: true, isClosed: t.isClosed)
        }
        return MentionInfo(title: savedTitle, colorHex: 0xA1A1AA, exists: false)
    }
}

/// Finds the @query being typed: an "@" at the start or after a space/bracket, then up to 40
/// characters with no line break, ending at the caret. Ranges are UTF-16.
enum MentionQuery {
    static func find(in text: String, caret: Int) -> (range: NSRange, query: String)? {
        let ns = text as NSString
        guard caret <= ns.length else { return nil }
        var i = caret - 1
        while i >= 0, caret - i <= 41 {
            let ch = ns.character(at: i)
            if ch == 10 || ch == 13 { return nil }
            if ch == 64 { // @
                let before = i == 0 ? nil : ns.character(at: i - 1)
                // Not after "[": that's an existing mention's label being edited
                let startsWord = before == nil || [32, 9, 40, 10].contains(before!)
                guard startsWord else { return nil }
                let range = NSRange(location: i, length: caret - i)
                let query = ns.substring(with: NSRange(location: i + 1, length: caret - i - 1))
                // "@ " right away isn't a mention
                if query.hasPrefix(" ") { return nil }
                return (range, query)
            }
            i -= 1
        }
        return nil
    }
}
