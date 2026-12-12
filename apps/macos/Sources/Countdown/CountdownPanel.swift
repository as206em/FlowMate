import AppKit
import Combine
import SwiftUI

/// The countdown's floating flip card (design: "Countdown timer popup concepts", concept D).
/// It floats above every app and Space. Setting and running sit in the bottom-right corner
/// (drag it anywhere; it stays there), and at zero the card jumps to the middle of the screen
/// with confetti and a chime that repeats until it's dismissed.
@MainActor
enum CountdownPanel {
    private static var panel: CountdownWindow?
    private static var hosting: NSHostingView<AnyView>?
    private static var observers: Set<AnyCancellable> = []
    private static var scrollMonitor: Any?
    /// Where the card's bottom-right corner sits, once the user dragged it (screen coordinates)
    private static var anchor: NSPoint?
    private static var settingFocus = SettingFocus()
    private static var chimes = 0
    /// Bumped each time a run finishes, so an older chime sequence stops
    private static var chimeRun = 0

    static var isVisible: Bool { panel?.isVisible ?? false }

    /// Opens the card: the wheel when nothing is counting, else the running card.
    static func show() {
        let panel = panel ?? makePanel()
        self.panel = panel
        layout(animated: false)
        if Countdown.shared.phase == .setting {
            panel.makeKeyAndOrderFront(nil)
        } else {
            panel.orderFrontRegardless()
        }
    }

    /// The countdown hotkey: opens the setup card, or a running one; on the open setup card it closes it.
    static func toggleFromShortcut() {
        if isVisible, Countdown.shared.phase == .setting {
            close()
        } else {
            show()
        }
    }

    /// Hides the card and stops the countdown (back to the wheel next time)
    static func close() {
        Countdown.shared.reset()
        panel?.orderOut(nil)
    }

    private static func makePanel() -> CountdownWindow {
        let panel = CountdownWindow(
            contentRect: NSRect(x: 0, y: 0, width: 260, height: 260),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        // Clicks on the running card's buttons don't take the keyboard; only the setup card does
        panel.becomesKeyOnlyIfNeeded = true
        panel.isMovableByWindowBackground = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.appearance = NSAppearance(named: .aqua)

        let hosting = NSHostingView(rootView: makeRoot())
        panel.contentView = hosting
        self.hosting = hosting

        let countdown = Countdown.shared
        countdown.onFinish = { finished() }
        countdown.$phase
            .removeDuplicates()
            .dropFirst()
            .sink { phase in
                DispatchQueue.main.async {
                    layout(animated: true)
                    guard isVisible else { return }
                    if phase == .setting {
                        panel.makeKey()
                    } else if panel.isKeyWindow {
                        // Started (or reached zero) from the setup card: the keyboard goes back
                        // to the app you were typing in
                        panel.orderOut(nil)
                        panel.orderFrontRegardless()
                    }
                }
            }
            .store(in: &observers)
        // The user dragged the card: it stays where they put it (not the centered alert)
        NotificationCenter.default.publisher(for: NSWindow.didMoveNotification, object: panel)
            .sink { _ in
                guard countdown.phase != .done, !isLayingOut else { return }
                anchor = NSPoint(x: panel.frame.maxX, y: panel.frame.minY)
            }
            .store(in: &observers)
        // Scrolling over the wheel turns it: the left half is minutes, the right half seconds
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
            guard event.window === panel, countdown.phase == .setting else { return event }
            settingFocus.scroll(event, isMinutes: event.locationInWindow.x < panel.frame.width / 2)
            return nil
        }
        return panel
    }

    private static var isLayingOut = false

    private static func makeRoot() -> AnyView {
        AnyView(CountdownCard().environmentObject(Countdown.shared).environmentObject(settingFocus))
    }
    private static var dragOrigin: (mouse: NSPoint, window: NSPoint)?

    /// Drag anywhere on the card to carry it: follows the pointer in screen coordinates
    static func dragWindow() {
        guard let panel else { return }
        let mouse = NSEvent.mouseLocation
        guard let start = dragOrigin else {
            dragOrigin = (mouse, panel.frame.origin)
            return
        }
        panel.setFrameOrigin(NSPoint(x: start.window.x + mouse.x - start.mouse.x,
                                     y: start.window.y + mouse.y - start.mouse.y))
    }

    static func endWindowDrag() {
        dragOrigin = nil
    }

    /// Sizes the window to the card; the corner card keeps its bottom-right corner, the alert centers.
    private static func layout(animated: Bool) {
        guard let panel, hosting != nil else { return }
        // Measured on a fresh view of the card for the phase as it is now: the window's own view
        // may not have redrawn yet right after the phase changed
        let size = NSHostingView(rootView: makeRoot()).fittingSize
        let mouse = NSEvent.mouseLocation
        let screen = panel.screen
            ?? NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) }
            ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return }
        var frame = NSRect(origin: .zero, size: size)
        if Countdown.shared.phase == .done {
            frame.origin = NSPoint(x: visible.midX - size.width / 2, y: visible.midY - size.height / 2)
        } else {
            let corner = anchor.flatMap { point in
                // The card's corner must still be on a screen (a display may have gone)
                NSScreen.screens.contains { NSPointInRect(NSPoint(x: point.x - 1, y: point.y + 1), $0.frame) } ? point : nil
            } ?? NSPoint(x: visible.maxX - 16, y: visible.minY + 16)
            frame.origin = NSPoint(x: corner.x - size.width, y: corner.y)
        }
        // The corner card gets the system's window shadow (drawn outside the window, so the
        // window can be exactly the card and never covers clicks around it); the centered alert
        // draws its own glow and confetti inside a larger window
        panel.hasShadow = Countdown.shared.phase != .done
        isLayingOut = true
        panel.setFrame(frame, display: true, animate: animated && panel.isVisible)
        isLayingOut = false
        // The shadow follows the card's rounded shape once it has drawn
        DispatchQueue.main.async { panel.invalidateShadow() }
    }

    // MARK: - At zero

    private static func finished() {
        panel?.orderFrontRegardless()
        chimes = 0
        chimeRun += 1
        chime(run: chimeRun)
    }

    /// A chime now and every 4 seconds while the alert is showing, six at most
    private static func chime(run: Int) {
        guard run == chimeRun, Countdown.shared.phase == .done, chimes < 6 else { return }
        chimes += 1
        (NSSound(named: "Glass") ?? NSSound(named: "Ping"))?.play()
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { chime(run: run) }
    }
}

/// Borderless panels can't become key by default; the wheel takes keys.
final class CountdownWindow: NSPanel {
    override var canBecomeKey: Bool { true }

    /// A click on the setup card gives it the keyboard back (↑/↓, typed minutes, ↵); the running
    /// card's buttons work without taking it (becomesKeyOnlyIfNeeded)
    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown, !isKeyWindow,
           MainActor.assumeIsolated({ Countdown.shared.phase == .setting }) {
            makeKey()
        }
        super.sendEvent(event)
    }
}

/// Which wheel the keys turn, the digits typed so far ("45" sets 45 minutes), and scroll wheel steps.
@MainActor
final class SettingFocus: ObservableObject {
    @Published var minutesFocused = true
    private var typed = ""
    private var typedAt = Date.distantPast
    private var scrollDistance: CGFloat = 0
    /// Trackpad travel per step (bigger is slower)
    private static let scrollStep: CGFloat = 32

    func type(_ digit: Character, now: Date = Date()) {
        if now.timeIntervalSince(typedAt) > 1.5 { typed = "" }
        typedAt = now
        typed = String((typed + String(digit)).suffix(3))
        guard let value = Int(typed) else { return }
        let countdown = Countdown.shared
        if minutesFocused {
            countdown.setMinutes(value)
            countdown.setSeconds(0)
        } else {
            countdown.setSeconds(value)
        }
    }

    func step(_ delta: Int, isMinutes: Bool) {
        let countdown = Countdown.shared
        if isMinutes {
            countdown.setMinutes(countdown.minutes + delta)
        } else {
            countdown.setSeconds(countdown.seconds + delta * Countdown.secondsStep)
        }
    }

    /// Fingers or wheel moving up means more, like dragging up, whatever the Natural scrolling
    /// setting. Trackpads move in small amounts: one step every 32 points; a mouse wheel steps per notch.
    func scroll(_ event: NSEvent, isMinutes: Bool) {
        minutesFocused = isMinutes
        let up = Self.upward(deltaY: event.scrollingDeltaY, inverted: event.isDirectionInvertedFromDevice)
        guard event.hasPreciseScrollingDeltas else {
            if up != 0 { step(up > 0 ? 1 : -1, isMinutes: isMinutes) }
            return
        }
        if event.phase == .began { scrollDistance = 0 }
        scrollDistance += up
        while abs(scrollDistance) >= Self.scrollStep {
            step(scrollDistance > 0 ? 1 : -1, isMinutes: isMinutes)
            scrollDistance -= scrollDistance > 0 ? Self.scrollStep : -Self.scrollStep
        }
    }

    /// How far the fingers or wheel moved up (negative: down). With Natural scrolling macOS
    /// reports the content's direction, so the sign flips back to the hand's.
    nonisolated static func upward(deltaY: CGFloat, inverted: Bool) -> CGFloat {
        inverted ? -deltaY : deltaY
    }
}

// MARK: - The card

private enum Card {
    static let ink = Color(hex: 0x18181B)
    static let tile = Color(hex: 0x2E2E33)
    static let dim = Color(hex: 0xA1A1AA)
    static let faint = Color(hex: 0x52525B)
}

/// The card for the current phase
struct CountdownCard: View {
    /// Room around the centered alert for its glow and confetti (the corner card has none)
    static let alertRoom: CGFloat = 48

    @EnvironmentObject private var countdown: Countdown

    var body: some View {
        Group {
            switch countdown.phase {
            case .setting: CountdownSetter()
            case .running, .paused: CountdownRunning()
            case .done: CountdownDone()
            }
        }
        // Hold anywhere on the card and move: the card follows (the wheels turn instead)
        .gesture(
            DragGesture(minimumDistance: 2)
                .onChanged { _ in CountdownPanel.dragWindow() }
                .onEnded { _ in CountdownPanel.endWindowDrag() }
        )
        // The alert's glow needs room inside the window, which clips anything past its edge
        .padding(countdown.phase == .done ? Self.alertRoom : 0)
        .focusLight()
    }
}

/// 1 · Set the time: minutes and seconds wheels and Start
private struct CountdownSetter: View {
    @EnvironmentObject private var countdown: Countdown
    @EnvironmentObject private var focus: SettingFocus

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Text("Countdown").font(.system(size: 12, weight: .semibold)).foregroundColor(Card.dim)
                Spacer()
                CloseButton { CountdownPanel.close() }
            }
            ZStack {
                RoundedRectangle(cornerRadius: 10).fill(Card.tile).frame(height: 44)
                HStack(spacing: 4) {
                    WheelColumn(value: countdown.minutes, range: 0...Countdown.maxMinutes, step: 1,
                                isFocused: focus.minutesFocused) { value in
                        focus.minutesFocused = true
                        countdown.setMinutes(value)
                    }
                    Text(":").font(.system(size: 30, weight: .bold)).foregroundColor(.white).offset(y: -2)
                    WheelColumn(value: countdown.seconds, range: 0...55, step: Countdown.secondsStep,
                                isFocused: !focus.minutesFocused) { value in
                        focus.minutesFocused = false
                        countdown.setSeconds(value)
                    }
                }
            }
            .frame(height: 150)
            Button { countdown.start() } label: {
                Text("Start")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundColor(Focus.onLive)
                    .frame(maxWidth: .infinity)
                    .frame(height: 40)
                    .background(RoundedRectangle(cornerRadius: 12).fill(Focus.live))
                    .opacity(countdown.canStart ? 1 : 0.5)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!countdown.canStart)
            Text("Scroll or ↑↓ to set · type 45 · ↵ start")
                .font(.system(size: 11))
                .foregroundColor(Card.dim)
        }
        .padding(16)
        .frame(width: 230)
        .background(RoundedRectangle(cornerRadius: 18).fill(Card.ink))
                .background(KeyDownMonitor { handle($0) })
    }

    /// ↑/↓ turn the focused wheel (⇧ by 5), ←/→ or Tab switch wheels, digits type minutes,
    /// ↵ starts, Esc closes.
    private func handle(_ event: NSEvent) -> Bool {
        // ⌘, ⌃ and ⌥ combinations are other shortcuts: let them through
        guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return false }
        let shift = event.modifierFlags.contains(.shift)
        switch event.keyCode {
        case 126: focus.step(shift ? 5 : 1, isMinutes: focus.minutesFocused)
        case 125: focus.step(shift ? -5 : -1, isMinutes: focus.minutesFocused)
        case 123: focus.minutesFocused = true
        case 124: focus.minutesFocused = false
        case 48: focus.minutesFocused.toggle()
        case 36, 76: countdown.start()
        case 53: CountdownPanel.close()
        default:
            guard let char = event.charactersIgnoringModifiers?.first, char.isASCII, char.isNumber else { return false }
            focus.type(char)
        }
        return true
    }
}

/// Five numbers around the picked one, the picked one large; click a neighbour to pick it.
private struct WheelColumn: View {
    let value: Int
    let range: ClosedRange<Int>
    let step: Int
    let isFocused: Bool
    let pick: (Int) -> Void

    /// The value when the drag began; the drag turns the wheel from there
    @State private var dragStart: Int?

    /// Points of mouse travel per step
    private static let dragStep: CGFloat = 28

    var body: some View {
        VStack(spacing: 0) {
            ForEach(-2...2, id: \.self) { offset in
                row(offset)
            }
        }
        .frame(width: 72)
        .contentShape(Rectangle())
        // Hold and move up or down, like scrolling: up for more, down for less
        .gesture(
            DragGesture(minimumDistance: 3)
                .onChanged { drag in
                    let start = dragStart ?? value
                    if dragStart == nil { dragStart = start }
                    let steps = Int((-drag.translation.height / Self.dragStep).rounded(.towardZero))
                    let target = start + steps * step
                    let next = range.upperBound == 55 ? ((target % 60) + 60) % 60 : min(max(target, range.lowerBound), range.upperBound)
                    if next != value { pick(next) }
                }
                .onEnded { _ in dragStart = nil }
        )
        .accessibilityElement(children: .ignore)
        .accessibilityValue(String(format: "%02d", value))
        .accessibilityAdjustableAction { direction in
            let target = value + (direction == .increment ? step : -step)
            if let next = wrap(target) { pick(next) }
        }
        .overlay(alignment: .center) {
            Capsule().fill(isFocused ? Focus.live : .clear).frame(width: 22, height: 3).offset(y: 21)
        }
        .animation(.easeOut(duration: 0.12), value: value)
    }

    @ViewBuilder
    private func row(_ offset: Int) -> some View {
        let candidate = value + offset * step
        let sizes: [CGFloat] = [16, 20, 36, 20, 16]
        let heights: [CGFloat] = [26, 30, 44, 30, 26]
        let index = offset + 2
        let shown = wrap(candidate)
        Text(shown.map { String(format: "%02d", $0) } ?? "")
            .font(.system(size: sizes[index], weight: .bold).monospacedDigit())
            .foregroundColor(offset == 0 ? .white : (abs(offset) == 1 ? Card.dim : Card.faint))
            .frame(width: 72, height: heights[index])
            .contentShape(Rectangle())
            .onTapGesture { if offset != 0, let shown { pick(shown) } }
    }

    /// Seconds wrap around (55 → 00); minutes stop at their ends
    private func wrap(_ candidate: Int) -> Int? {
        if range.upperBound == 55 { return ((candidate % 60) + 60) % 60 }
        return range.contains(candidate) ? candidate : nil
    }
}

/// 2 · Ticking down: flip digits, a progress bar and (on hover) pause, +5 min and stop
private struct CountdownRunning: View {
    @EnvironmentObject private var countdown: Countdown
    @State private var hovering = false

    var body: some View {
        let paused = countdown.phase == .paused
        VStack(alignment: .leading, spacing: 8) {
            FlipClock(seconds: countdown.remaining, accentLast: !paused, size: .large)
                .opacity(paused ? 0.55 : 1)
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(Card.tile)
                    Capsule().fill(Focus.live).frame(width: proxy.size.width * countdown.progress)
                        .animation(.linear(duration: 0.2), value: countdown.progress)
                }
            }
            .frame(height: 4)
            HStack(spacing: 6) {
                RunningButton(systemImage: paused ? "play.fill" : "pause.fill", label: paused ? "Resume" : "Pause") {
                    countdown.togglePause()
                }
                RunningButton(text: "+5 min", label: "Add 5 minutes") { countdown.addTime(5 * 60) }
                Spacer(minLength: 0)
                if paused {
                    Text("Paused").font(.system(size: 11, weight: .semibold)).foregroundColor(Card.dim)
                }
                RunningButton(systemImage: "xmark", label: "Stop countdown") { CountdownPanel.close() }
            }
            .opacity(hovering || paused ? 1 : 0.5)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 16).fill(Card.ink))
                .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.15), value: hovering)
        .help("Drag to move")
    }
}

private struct RunningButton: View {
    var systemImage: String?
    var text: String?
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Group {
                if let systemImage {
                    Image(systemName: systemImage).font(.system(size: 10, weight: .bold))
                } else if let text {
                    Text(text).font(.system(size: 11, weight: .semibold)).fixedSize()
                }
            }
            .foregroundColor(.white)
            .padding(.horizontal, systemImage == nil ? 8 : 0)
            .frame(minWidth: 26, minHeight: 24)
            .background(RoundedRectangle(cornerRadius: 7).fill(Card.tile))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .help(label)
    }
}

private struct CloseButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 10, weight: .bold))
                .foregroundColor(Card.dim)
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Close")
        .help("Close (esc)")
    }
}

/// 3 · At zero: the orange card with 00:00, confetti bursting behind it and a gentle pulse
private struct CountdownDone: View {
    @EnvironmentObject private var countdown: Countdown

    var body: some View {
        TimelineView(.animation) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            ZStack {
                Confetti(time: t)
                card.scaleEffect(1 + 0.025 * sin(t * 2 * .pi))
            }
        }
        .frame(width: 420, height: 340)
    }

    private var card: some View {
        VStack(spacing: 10) {
            FlipClock(seconds: 0, accentLast: false, size: .small)
            Text("Time’s up!").font(.system(size: 22, weight: .heavy)).foregroundColor(Focus.onLive)
            Text("\(Countdown.lengthName(countdown.duration)) countdown")
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(Focus.onLive.opacity(0.75))
            HStack(spacing: 8) {
                DoneButton(title: "+5 min", dark: false) { countdown.addTime(5 * 60) }
                DoneButton(title: "Again", dark: false) { countdown.start() }
                DoneButton(title: "Dismiss", dark: true) { CountdownPanel.close() }
            }
            .padding(.top, 2)
        }
        .padding(18)
        .frame(width: 260)
        .background(RoundedRectangle(cornerRadius: 20).fill(Focus.live))
        .shadow(color: Focus.live.opacity(0.45), radius: 24, y: 12)
    }
}

private struct DoneButton: View {
    let title: String
    let dark: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(dark ? .white : Focus.onLive)
                .frame(maxWidth: .infinity)
                .frame(height: 34)
                .background(RoundedRectangle(cornerRadius: 10).fill(dark ? Card.ink : Focus.onLive.opacity(0.14)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Dots and squares bursting out from the middle, in waves
private struct Confetti: View {
    let time: TimeInterval

    private static let colors: [Color] = [Focus.live, Focus.done, Color(hex: 0xE0A020), Focus.ok, Color(hex: 0x4EA1F5)]
    private static let count = 18

    var body: some View {
        Canvas { context, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            for i in 0..<Self.count {
                let seed = Double(i)
                let angle = seed / Double(Self.count) * 2 * .pi + sin(seed * 1.7) * 0.3
                let reach = 150 + 40 * sin(seed * 2.3)
                let cycle = 1.4
                let progress = ((time + seed * 0.13).truncatingRemainder(dividingBy: cycle)) / cycle
                let eased = 1 - pow(1 - progress, 2)
                let x = center.x + cos(angle) * reach * eased
                let y = center.y + sin(angle) * reach * 0.8 * eased + 30 * progress * progress
                let side = (i % 3 == 0 ? 10.0 : 8.0) * (1 - 0.5 * progress)
                let rect = CGRect(x: x - side / 2, y: y - side / 2, width: side, height: side)
                let shape = i % 2 == 0 ? Path(ellipseIn: rect) : Path(roundedRect: rect, cornerRadius: 2)
                context.fill(shape, with: .color(Self.colors[i % Self.colors.count].opacity(1 - progress)))
            }
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Flip digits

/// MM:SS on dark tiles; each digit flips over when it changes
struct FlipClock: View {
    enum Size { case large, small }

    let seconds: Int
    let accentLast: Bool
    let size: Size

    var body: some View {
        let text = Countdown.clock(seconds)
        let minutes = Array(text.split(separator: ":")[0])
        let secs = Array(text.split(separator: ":")[1])
        HStack(spacing: 4) {
            ForEach(Array(minutes.enumerated()), id: \.offset) { _, digit in tile(digit, accent: false) }
            Text(":")
                .font(.system(size: size == .large ? 32 : 26, weight: .heavy))
                .foregroundColor(size == .large ? Focus.text3 : Focus.onLive)
            tile(secs[0], accent: false)
            tile(secs[1], accent: accentLast)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(seconds / 60) minutes \(seconds % 60) seconds left")
    }

    private func tile(_ digit: Character, accent: Bool) -> some View {
        let large = size == .large
        return ZStack {
            Text(String(digit))
                .font(.system(size: large ? 40 : 30, weight: .heavy).monospacedDigit())
                .foregroundColor(large ? (accent ? Focus.live : .white) : Focus.onLive)
                .id(digit)
                .transition(.flip)
            Rectangle().fill(large ? Card.ink.opacity(0.7) : Focus.onLive.opacity(0.12)).frame(height: 1)
        }
        .frame(width: large ? 38 : 30, height: large ? 56 : 42)
        .background(RoundedRectangle(cornerRadius: large ? 8 : 7).fill(large ? Card.tile : Focus.onLive.opacity(0.14)))
        .clipShape(RoundedRectangle(cornerRadius: large ? 8 : 7))
        .animation(.easeInOut(duration: 0.3), value: digit)
    }
}

private struct FlipModifier: ViewModifier {
    let angle: Double

    func body(content: Content) -> some View {
        content
            .rotation3DEffect(.degrees(angle), axis: (x: 1, y: 0, z: 0), perspective: 0.6)
            .opacity(1 - min(abs(angle) / 60, 1))
    }
}

private extension AnyTransition {
    /// The new digit flips down from the top while the old one falls away
    static var flip: AnyTransition {
        .asymmetric(
            insertion: .modifier(active: FlipModifier(angle: -90), identity: FlipModifier(angle: 0)),
            removal: .modifier(active: FlipModifier(angle: 90), identity: FlipModifier(angle: 0))
        )
    }
}
