import SwiftUI
import AppKit

// MARK: - Typing @ in the editor

/// Watches the Markdown editor for an @query and shows the suggestions under the caret.
/// ↑/↓ pick, ↩ or ⇥ inserts, Esc closes; clicking a line inserts it too.
@MainActor
final class MentionController: ObservableObject {
    @Published private(set) var query: String?
    @Published private(set) var results: [MentionCandidate] = []
    @Published var selected = 0
    /// Below the caret, in the editor's coordinates
    @Published private(set) var caret: CGRect = .zero
    /// True when there's no room under the caret in the visible part of the editor (the scroll
    /// view would clip the list) but there is above it
    @Published private(set) var opensAbove = false

    weak var store: TaskStore?
    fileprivate weak var textView: NSTextView?
    private var range = NSRange(location: 0, length: 0)
    /// The @ the user closed with Esc; stays closed until they type somewhere else
    private var dismissedAt: Int?

    var isActive: Bool { query != nil && !results.isEmpty }

    /// Called after every edit and caret move
    func update(from textView: NSTextView) {
        self.textView = textView
        let selection = textView.selectedRange()
        guard selection.length == 0, let found = MentionQuery.find(in: textView.string, caret: selection.location) else {
            close()
            dismissedAt = nil
            return
        }
        if dismissedAt == found.range.location { return }
        range = found.range
        if query != found.query {
            query = found.query
            results = store?.mentionCandidates(found.query) ?? []
            selected = 0
        }
        caret = Self.rect(of: found.range.location, in: textView)
        let visible = textView.visibleRect
        let height = popupHeight
        opensAbove = caret.maxY + 4 + height > visible.maxY && caret.minY - 4 - height >= visible.minY
    }

    /// About how tall the list is: 30pt a line, the hint and padding
    var popupHeight: CGFloat { CGFloat(results.count) * 30 + 34 }

    func move(_ delta: Int) {
        guard !results.isEmpty else { return }
        selected = (selected + delta + results.count) % results.count
    }

    func dismiss() {
        dismissedAt = range.location
        close()
    }

    /// Replaces "@query" with the mention's Markdown and a space, as one undo step
    func choose(_ candidate: MentionCandidate? = nil) {
        guard let textView, let candidate = candidate ?? results[safe: selected] else { return }
        let replacement = Mention.markdown(candidate.mention, title: candidate.title) + " "
        let target = range
        guard NSMaxRange(target) <= (textView.string as NSString).length else { return close() }
        textView.window?.makeFirstResponder(textView)
        if textView.shouldChangeText(in: target, replacementString: replacement) {
            textView.textStorage?.replaceCharacters(in: target, with: replacement)
            textView.didChangeText()
        }
        textView.setSelectedRange(NSRange(location: target.location + (replacement as NSString).length, length: 0))
        close()
    }

    private func close() {
        if query != nil { query = nil }
        if !results.isEmpty { results = [] }
    }

    private static func rect(of location: Int, in textView: NSTextView) -> CGRect {
        guard let layout = textView.layoutManager, let container = textView.textContainer else { return .zero }
        let glyphs = layout.glyphRange(forCharacterRange: NSRange(location: location, length: 1), actualCharacterRange: nil)
        var rect = layout.boundingRect(forGlyphRange: glyphs, in: container)
        if glyphs.length == 0 { rect = layout.extraLineFragmentRect }
        let origin = textView.textContainerOrigin
        return rect.offsetBy(dx: origin.x, dy: origin.y)
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}

/// The suggestions list under the caret
struct MentionPopup: View {
    @ObservedObject var controller: MentionController

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(controller.results.enumerated()), id: \.element.id) { index, candidate in
                Button { controller.choose(candidate) } label: {
                    HStack(spacing: 8) {
                        MentionIcon(mention: candidate.mention, color: Color(hex: candidate.colorHex))
                            .frame(width: 18)
                        if case let .task(id) = candidate.mention {
                            Text(Mention.shortId(id)).font(Focus.mono.weight(.medium)).foregroundColor(Focus.text3)
                        }
                        Text(candidate.title).font(Focus.control).foregroundColor(Focus.text).lineLimit(1)
                        Spacer(minLength: 8)
                        Text(candidate.detail).font(Focus.meta).foregroundColor(Focus.text3).lineLimit(1)
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 30)
                    .background(RoundedRectangle(cornerRadius: 6).fill(index == controller.selected ? Focus.hover : .clear))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { if $0 { controller.selected = index } }
            }
            Text("↑↓ to pick · ↩ to insert · esc to close")
                .font(.system(size: 11))
                .foregroundColor(Focus.text3)
                .padding(.horizontal, 10)
                .padding(.top, 4)
                .padding(.bottom, 2)
        }
        .padding(5)
        .frame(width: 360)
        .background(RoundedRectangle(cornerRadius: 10).fill(Focus.raised))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Focus.hairline, lineWidth: 1))
        .shadow(color: .black.opacity(0.14), radius: 14, y: 6)
    }
}

/// Folder for a project, a diamond for a milestone, a circle-check for a task
struct MentionIcon: View {
    let mention: Mention
    let color: Color

    var body: some View {
        Image(systemName: Self.symbol(mention))
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundColor(color)
    }

    static func symbol(_ mention: Mention) -> String {
        switch mention {
        case .project: return "folder.fill"
        case .milestone: return "diamond.fill"
        case .task: return "checkmark.circle"
        }
    }
}

// MARK: - Showing mentions in the preview

enum MentionRendering {
    /// A preview line. Without mentions it's one Text (Markdown styled as before). With mentions,
    /// the words flow left to right and each mention is a real chip view: icon and name inside
    /// one rounded, bordered pill; a task also shows its short id. A click opens it.
    @MainActor @ViewBuilder
    static func view(_ markdown: String, store: TaskStore, lineSpacing: CGFloat) -> some View {
        let attributed = MarkdownBlocks.inline(markdown, keepingMentions: true)
        if !attributed.runs.contains(where: { $0.link.flatMap(Mention.init(url:)) != nil }) {
            Text(attributed).lineSpacing(lineSpacing)
        } else {
            InlineFlow(lineSpacing: lineSpacing) {
                ForEach(Array(pieces(attributed).enumerated()), id: \.offset) { _, piece in
                    switch piece {
                    case let .words(text): Text(text)
                    case let .mention(mention, url, saved):
                        MentionChip(mention: mention, url: url, info: store.mentionInfo(mention, savedTitle: saved))
                    }
                }
            }
        }
    }

    enum Piece {
        case words(AttributedString)
        case mention(Mention, URL, saved: String)
    }

    /// Words (each with its trailing spaces, so lines can break between them) and mentions
    static func pieces(_ attributed: AttributedString) -> [Piece] {
        var pieces: [Piece] = []
        for run in attributed.runs {
            let slice = AttributedString(attributed[run.range])
            if let url = run.link, let mention = Mention(url: url) {
                let saved = String(slice.characters).trimmingCharacters(in: CharacterSet(charactersIn: "@"))
                pieces.append(.mention(mention, url, saved: saved))
                continue
            }
            var current = slice.startIndex
            var sawSpace = false
            var index = slice.startIndex
            while index < slice.endIndex {
                let isSpace = slice.characters[index].isWhitespace
                if !isSpace, sawSpace {
                    pieces.append(.words(AttributedString(slice[current..<index])))
                    current = index
                    sawSpace = false
                }
                if isSpace { sawSpace = true }
                index = slice.characters.index(after: index)
            }
            if current < slice.endIndex { pieces.append(.words(AttributedString(slice[current..<slice.endIndex]))) }
        }
        // Spaces stick to the word before them, so a wrapped line never starts with one
        var merged: [Piece] = []
        for piece in pieces {
            if case let .words(text) = piece, text.characters.allSatisfy(\.isWhitespace),
               case let .words(previous)? = merged.last {
                merged[merged.count - 1] = .words(previous + text)
            } else {
                merged.append(piece)
            }
        }
        return merged
    }
}

/// A mention in the preview: icon and name in one pill with a thin border, tinted with the
/// project's color. Done tasks and reached milestones are struck through; deleted ones are gray.
struct MentionChip: View {
    @Environment(\.openURL) private var openURL
    let mention: Mention
    let url: URL
    let info: MentionInfo

    @State private var hovering = false

    var body: some View {
        let color = info.exists ? Color(hex: info.colorHex) : Focus.text3
        Button { openURL(url) } label: {
            HStack(spacing: 4) {
                MentionIcon(mention: mention, color: color)
                if case let .task(id) = mention {
                    Text(Mention.shortId(id))
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        .foregroundColor(Focus.text2)
                }
                Text(info.title)
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundColor(info.exists ? Focus.text : Focus.text3)
                    .strikethrough(!info.exists || info.isClosed, color: Focus.text3)
                    .lineLimit(1)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(RoundedRectangle(cornerRadius: 6).fill(color.opacity(hovering ? 0.2 : 0.12)))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(color.opacity(0.4), lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.trailing, 4)
        .onHover { hovering = $0 }
        .help(info.exists ? "Open" : "Deleted")
    }
}

/// Lays pieces out like text: left to right, wrapping, each line's items centered on one another.
struct InlineFlow: Layout {
    var lineSpacing: CGFloat = 6

    private func lines(_ width: CGFloat, _ subviews: Subviews) -> [(items: [(Int, CGSize)], height: CGFloat)] {
        var lines: [(items: [(Int, CGSize)], height: CGFloat)] = [([], 0)]
        var x: CGFloat = 0
        for (i, view) in subviews.enumerated() {
            var size = view.sizeThatFits(.unspecified)
            // Wider than a whole line (a long word, text without spaces, a long chip): give it the
            // line's width so the text wraps or the chip's title shortens, on a line of its own
            if size.width > width, width.isFinite {
                size = view.sizeThatFits(ProposedViewSize(width: width, height: nil))
                size.width = min(size.width, width)
            }
            if x > 0, x + size.width > width {
                lines.append(([], 0))
                x = 0
            }
            lines[lines.count - 1].items.append((i, size))
            lines[lines.count - 1].height = max(lines[lines.count - 1].height, size.height)
            x += size.width
        }
        return lines
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        let all = lines(width, subviews)
        let height = all.map(\.height).reduce(0, +) + lineSpacing * CGFloat(max(0, all.count - 1))
        let widest = all.map { $0.items.map(\.1.width).reduce(0, +) }.max() ?? 0
        return CGSize(width: proposal.width ?? widest, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for line in lines(bounds.width, subviews) {
            var x = bounds.minX
            for (i, size) in line.items {
                subviews[i].place(at: CGPoint(x: x, y: y + (line.height - size.height) / 2), proposal: ProposedViewSize(size))
                x += size.width
            }
            y += line.height + lineSpacing
        }
    }
}

/// Opens `flowmate:` links from the preview: a project's tasks, a milestone's roadmap, a task's panel.
struct MentionOpener: ViewModifier {
    @EnvironmentObject private var store: TaskStore
    @EnvironmentObject private var model: TasksViewModel

    func body(content: Content) -> some View {
        content.environment(\.openURL, OpenURLAction { url in
            guard let mention = Mention(url: url) else { return .systemAction }
            switch mention {
            case let .project(id):
                if store.project(id) != nil { model.select(.project(id)) }
            case let .milestone(projectId, _):
                if store.project(projectId) != nil { model.showRoadmap(of: projectId) }
            case let .task(id):
                if store.task(id) != nil { model.openTask(id) }
            }
            return .handled
        })
    }
}
