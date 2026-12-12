import Foundation

/// The countdown in the floating flip card (CountdownPanel): pick a time (30:00 by default, the
/// last one used after that), start it, and at zero it says so until dismissed.
/// Separate from task timers: it counts down, isn't logged and belongs to no task.
@MainActor
final class Countdown: ObservableObject {
    static let shared = Countdown()

    enum Phase: Equatable {
        /// The wheel is showing; nothing is counting
        case setting
        case running
        case paused
        /// Reached zero; showing the alert until dismissed
        case done
    }

    static let defaultDuration = 30 * 60
    static let maxMinutes = 180
    /// The seconds wheel moves in steps of 5
    static let secondsStep = 5
    static let durationKey = "countdown.lastDuration"

    @Published private(set) var phase: Phase = .setting
    /// The time picked on the wheel, in seconds
    @Published private(set) var duration: Int
    /// Seconds left in this run (shown on the flip digits)
    @Published private(set) var remaining: Int
    /// The length of this run, added time included (for the progress bar)
    @Published private(set) var total: Int

    /// Called once each time a run reaches zero
    var onFinish: (() -> Void)?

    private var endDate: Date?
    private var ticker: Timer?
    private let defaults: UserDefaults?

    init(defaults: UserDefaults? = .standard) {
        self.defaults = defaults
        let saved = defaults?.integer(forKey: Self.durationKey) ?? 0
        let duration = saved > 0 ? Self.clamp(saved) : Self.defaultDuration
        self.duration = duration
        remaining = duration
        total = duration
    }

    // MARK: - The wheel

    var minutes: Int { duration / 60 }
    var seconds: Int { duration % 60 }

    func setMinutes(_ value: Int) {
        setDuration(min(max(value, 0), Self.maxMinutes) * 60 + seconds)
    }

    func setSeconds(_ value: Int) {
        let step = Self.secondsStep
        let wrapped = ((value % 60) + 60) % 60
        setDuration(minutes * 60 + wrapped / step * step)
    }

    private func setDuration(_ value: Int) {
        guard phase == .setting else { return }
        duration = Self.clamp(value)
        remaining = duration
        total = duration
    }

    private static func clamp(_ value: Int) -> Int {
        min(max(value, 0), maxMinutes * 60 + 55)
    }

    var canStart: Bool { duration > 0 }

    // MARK: - Running

    var progress: Double { total > 0 ? Double(remaining) / Double(total) : 0 }

    func start(now: Date = Date()) {
        guard canStart else { return }
        defaults?.set(duration, forKey: Self.durationKey)
        total = duration
        remaining = duration
        endDate = now.addingTimeInterval(TimeInterval(duration))
        phase = .running
        startTicking()
    }

    func pause(now: Date = Date()) {
        guard phase == .running else { return }
        tick(now: now)
        guard phase == .running else { return }
        endDate = nil
        phase = .paused
        stopTicking()
    }

    func resume(now: Date = Date()) {
        guard phase == .paused else { return }
        endDate = now.addingTimeInterval(TimeInterval(remaining))
        phase = .running
        startTicking()
    }

    func togglePause(now: Date = Date()) {
        phase == .paused ? resume(now: now) : pause(now: now)
    }

    /// +5 min: more time on the clock; at zero it starts counting again
    func addTime(_ seconds: Int, now: Date = Date()) {
        switch phase {
        case .setting:
            return
        case .running:
            endDate = endDate?.addingTimeInterval(TimeInterval(seconds))
            remaining += seconds
            total += seconds
        case .paused:
            remaining += seconds
            total += seconds
        case .done:
            remaining = seconds
            total = seconds
            endDate = now.addingTimeInterval(TimeInterval(seconds))
            phase = .running
            startTicking()
        }
    }

    /// Back to the wheel, with the last time picked
    func reset() {
        stopTicking()
        endDate = nil
        remaining = duration
        total = duration
        phase = .setting
    }

    /// Recounts the time left; reaching zero ends the run
    func tick(now: Date = Date()) {
        guard phase == .running, let endDate else { return }
        let left = Int(ceil(endDate.timeIntervalSince(now) - 0.001))
        // Only when the shown second changes: each assignment redraws everything watching
        if remaining != max(0, left) { remaining = max(0, left) }
        if left <= 0 { finish() }
    }

    private func finish() {
        stopTicking()
        endDate = nil
        remaining = 0
        phase = .done
        onFinish?()
    }

    private func startTicking() {
        stopTicking()
        let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        ticker = timer
    }

    private func stopTicking() {
        ticker?.invalidate()
        ticker = nil
    }

    // MARK: - Display

    /// "30:00", "105:00", "0:45"
    static func clock(_ seconds: Int) -> String {
        String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }

    /// "30 min", "1 min 30 s", "45 s"
    static func lengthName(_ seconds: Int) -> String {
        let m = seconds / 60, s = seconds % 60
        if m == 0 { return "\(s) s" }
        return s == 0 ? "\(m) min" : "\(m) min \(s) s"
    }
}
