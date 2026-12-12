import XCTest
@testable import FlowMate

@MainActor
final class CountdownTests: XCTestCase {
    private func make() -> Countdown {
        let defaults = UserDefaults(suiteName: "CountdownTests-\(UUID())")!
        return Countdown(defaults: defaults)
    }

    func testStartsAtThirtyMinutes() {
        let countdown = make()
        XCTAssertEqual(countdown.phase, .setting)
        XCTAssertEqual(countdown.duration, 30 * 60)
        XCTAssertEqual(Countdown.clock(countdown.remaining), "30:00")
    }

    func testWheelClampsAndWrapsSeconds() {
        let countdown = make()
        countdown.setMinutes(500)
        XCTAssertEqual(countdown.minutes, Countdown.maxMinutes)
        countdown.setMinutes(-3)
        XCTAssertEqual(countdown.minutes, 0)
        countdown.setSeconds(-5)
        XCTAssertEqual(countdown.seconds, 55)
        countdown.setSeconds(62)
        XCTAssertEqual(countdown.seconds, 0)
        XCTAssertFalse(countdown.canStart)
    }

    func testCountsDownAndFinishesOnce() {
        let countdown = make()
        var finished = 0
        countdown.onFinish = { finished += 1 }
        countdown.setMinutes(1)
        let start = Date()
        countdown.start(now: start)
        countdown.tick(now: start.addingTimeInterval(15.2))
        XCTAssertEqual(countdown.remaining, 45)
        countdown.tick(now: start.addingTimeInterval(61))
        XCTAssertEqual(countdown.phase, .done)
        XCTAssertEqual(countdown.remaining, 0)
        countdown.tick(now: start.addingTimeInterval(70))
        XCTAssertEqual(finished, 1)
    }

    func testPauseHoldsTheTime() {
        let countdown = make()
        let start = Date()
        countdown.start(now: start)
        countdown.pause(now: start.addingTimeInterval(60))
        XCTAssertEqual(countdown.remaining, 29 * 60)
        countdown.resume(now: start.addingTimeInterval(600))
        countdown.tick(now: start.addingTimeInterval(660))
        XCTAssertEqual(countdown.remaining, 28 * 60)
    }

    func testAddTimeAtZeroRunsAgain() {
        let countdown = make()
        countdown.setMinutes(1)
        let start = Date()
        countdown.start(now: start)
        countdown.tick(now: start.addingTimeInterval(60))
        XCTAssertEqual(countdown.phase, .done)
        countdown.addTime(300, now: start.addingTimeInterval(65))
        XCTAssertEqual(countdown.phase, .running)
        XCTAssertEqual(countdown.remaining, 300)
        countdown.reset()
        XCTAssertEqual(countdown.phase, .setting)
        XCTAssertEqual(countdown.remaining, 60)
    }

    func testRemembersTheLastTime() {
        let defaults = UserDefaults(suiteName: "CountdownTests-\(UUID())")!
        let first = Countdown(defaults: defaults)
        first.setMinutes(45)
        first.start()
        first.reset()
        XCTAssertEqual(Countdown(defaults: defaults).duration, 45 * 60)
    }

    func testScrollUpMeansMoreWhateverTheScrollSetting() {
        // Natural scrolling reports the content's direction: fingers up gives a negative delta
        XCTAssertGreaterThan(SettingFocus.upward(deltaY: -3, inverted: true), 0)
        XCTAssertGreaterThan(SettingFocus.upward(deltaY: 3, inverted: false), 0)
        XCTAssertLessThan(SettingFocus.upward(deltaY: 3, inverted: true), 0)
    }

    func testTickRepublishesOnlyWhenTheSecondChanges() {
        let countdown = make()
        let start = Date()
        countdown.start(now: start)
        var changes = 0
        let watch = countdown.objectWillChange.sink { changes += 1 }
        countdown.tick(now: start.addingTimeInterval(0.2))
        countdown.tick(now: start.addingTimeInterval(0.4))
        XCTAssertEqual(changes, 0, "still 30:00")
        countdown.tick(now: start.addingTimeInterval(1.1))
        XCTAssertEqual(changes, 1)
        watch.cancel()
    }
}
