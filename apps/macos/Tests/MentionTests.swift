import XCTest
@testable import FlowMate

@MainActor
final class MentionTests: XCTestCase {
    func testURLRoundTrip() {
        let a = UUID(), b = UUID()
        for m in [Mention.project(a), .task(a), .milestone(projectId: a, id: b)] {
            XCTAssertEqual(Mention(url: m.url), m)
        }
        XCTAssertNil(Mention(url: URL(string: "https://example.com/task/\(a)")!))
        XCTAssertEqual(Mention.markdown(.project(a), title: "A [b]"), "[@A (b)](flowmate://project/\(a.uuidString))")
    }

    func testPiecesSplitWordsAroundMentions() {
        let id = UUID()
        let md = "See **this** " + Mention.markdown(.task(id), title: "Fix it") + " now"
        let pieces = MentionRendering.pieces(MarkdownBlocks.inline(md, keepingMentions: true))
        let shapes: [String] = pieces.map {
            switch $0 {
            case let .words(t): return String(t.characters)
            case let .mention(m, _, saved): return m == .task(id) ? "<\(saved)>" : "?"
            }
        }
        XCTAssertEqual(shapes, ["See ", "this ", "<Fix it>", " ", "now"])
    }

    func testFindQuery() {
        XCTAssertEqual(MentionQuery.find(in: "see @lau", caret: 8)?.query, "lau")
        XCTAssertEqual(MentionQuery.find(in: "@", caret: 1)?.query, "")
        XCTAssertNil(MentionQuery.find(in: "mail a@b", caret: 8), "not after a letter")
        XCTAssertNil(MentionQuery.find(in: "@x\nhi", caret: 5), "not across lines")
        XCTAssertNil(MentionQuery.find(in: "@ hi", caret: 4))
        XCTAssertNil(MentionQuery.find(in: "[@Lau](flowmate://project/x)", caret: 5), "not inside a mention's label")
    }

    func testCandidatesAndInfo() async {
        let store = TaskStore(repository: InMemoryWorkspaceRepository(.empty), saveDelay: 0.05)
        await store.load()
        let pid = store.addProject(name: "Launch site")!
        let mid = store.addMilestone(to: pid, title: "Launch beta", targetDate: Date())!
        let tid = store.addTask(title: "Write launch post", projectId: pid)!
        let found = store.mentionCandidates("launch").map(\.mention)
        XCTAssertEqual(Set(found), [.project(pid), .milestone(projectId: pid, id: mid), .task(tid)])
        XCTAssertEqual(found.first, .project(pid), "name starts with it, and projects first")
        store.renameMilestone(mid, in: pid, to: "Beta out")
        XCTAssertEqual(store.mentionInfo(.milestone(projectId: pid, id: mid), savedTitle: "x").title, "Beta out")
        let gone = store.mentionInfo(.task(UUID()), savedTitle: "Old")
        XCTAssertFalse(gone.exists)
        XCTAssertEqual(gone.title, "Old")
    }
}

private extension TaskStore {
    func renameMilestone(_ id: UUID, in pid: UUID, to title: String) {
        updateMilestone(id, in: pid, title: title)
    }
}
