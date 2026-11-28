import XCTest
@testable import TaskPanelCore

/// Only input that a device of the Mac gave (the mouse, the trackpad, the keyboard) is the person's. The listening
/// tap also sees events that no device gave and that have no mark: macOS makes them when a window of ClawdTime
/// moves, comes up or goes, and when an app comes to the front. These are rules only: no event is made here.
final class OwnerInputSourceTests: XCTestCase {
  /// A Mac in a test: when a device last gave input, and what the tap of the hands sees.
  private struct FakeMac {
    var watch = HandsOwnerWatch()
    /// When a device last gave input. As on the Mac of the report: nobody touched it for 150 s.
    var device = -150.0
    /// An event of the hands: it carries their mark. No device gave it.
    mutating func hands(at time: Double) {
      watch.saw(at: time, mark: HandsOwnerWatch.handsMark, hidIdle: time - device)
    }
    /// An event with no mark that no device gave: macOS made it.
    mutating func madeByTheMac(at time: Double) { watch.saw(at: time, mark: 0, hidIdle: time - device) }
    /// The person moved the mouse or pressed a key at `time`. The tap reads it `late` seconds after.
    mutating func person(at time: Double, late: Double = 0) {
      device = time
      watch.saw(at: time + late, mark: 0, hidIdle: late)
    }
    /// The look at `began`, with events of macOS during it.
    mutating func look(at began: Double) {
      watch.begin(at: began, input: false)
      madeByTheMac(at: began + 0.1)
      madeByTheMac(at: began + 0.2)
      watch.looked(began: began)
    }
    /// A plan of `seconds` after the look: the mascot, the bar and the guided cursor move, and macOS makes events.
    mutating func plan(from start: Double, seconds: Double) {
      for step in 0..<Int(seconds * 10) {
        let time = start + Double(step) * 0.1
        madeByTheMac(at: time)
        if step % 3 == 0 { hands(at: time + 0.05) }
      }
    }
  }

  func testATenSecondPlanWithOnlyEventsOfClawdTimeAndMacOSHoldsNothing() {
    var mac = FakeMac()
    mac.watch.listen(at: 0)
    mac.look(at: 0)
    XCTAssertFalse(mac.watch.acted, "the look: nobody touched the Mac")
    mac.plan(from: 0.5, seconds: 10)
    // open_app Calculator, planned from the look of 0 s.
    mac.watch.begin(at: 10.5, input: true)
    XCTAssertFalse(mac.watch.acted, "open_app: nobody touched the Mac during the plan")
    // The app comes to the front, and macOS makes events for it.
    mac.madeByTheMac(at: 10.8)
    mac.madeByTheMac(at: 11.2)
    XCTAssertFalse(mac.watch.acted, "the app came to the front: nobody touched the Mac")
  }

  func testTheMouseOfThePersonInTheTenSecondPlanHoldsTheNextInput() {
    var mac = FakeMac()
    mac.watch.listen(at: 0)
    mac.look(at: 0)
    mac.plan(from: 0.5, seconds: 5)
    mac.person(at: 5.5)
    mac.plan(from: 5.6, seconds: 5)
    mac.watch.begin(at: 10.6, input: true)
    XCTAssertTrue(mac.watch.acted)
  }

  func testAKeyOfThePersonDuringACommandCountsAtOnce() {
    var mac = FakeMac()
    mac.watch.listen(at: 0)
    mac.look(at: 0)
    mac.plan(from: 0.5, seconds: 2)
    mac.watch.begin(at: 2.5, input: true)
    mac.hands(at: 2.6)
    mac.madeByTheMac(at: 2.7)
    XCTAssertFalse(mac.watch.acted)
    mac.person(at: 2.8)
    XCTAssertTrue(mac.watch.acted)
  }

  func testInputThatTheTapReadsLateStillCounts() {
    var mac = FakeMac()
    mac.watch.listen(at: 0)
    mac.look(at: 0)
    // The panel was busy for 2 s: the tap reads the move of 4 s at 6 s.
    mac.person(at: 4, late: 2)
    mac.watch.begin(at: 7, input: true)
    XCTAssertTrue(mac.watch.acted)
    // During a command too.
    mac.look(at: 8)
    mac.watch.begin(at: 9, input: true)
    XCTAssertFalse(mac.watch.acted)
    mac.person(at: 9.2, late: 1.5)
    XCTAssertTrue(mac.watch.acted)
  }

  func testInputBeforeTheTapListenedDoesNotCountLater() {
    var mac = FakeMac()
    // The person pressed Return in the chat at 0.4 s. The run began, and the tap listened from 1 s.
    mac.device = 0.4
    mac.watch.listen(at: 1)
    mac.madeByTheMac(at: 1.5)
    // An input with no look before it.
    mac.watch.begin(at: 2, input: true)
    XCTAssertFalse(mac.watch.acted)
    // A move after the tap listened counts, also with no look.
    mac.person(at: 2.5)
    mac.watch.begin(at: 3, input: true)
    XCTAssertTrue(mac.watch.acted)
  }

  func testTheEventsOfTheHandsNeverCount() {
    var watch = HandsOwnerWatch()
    watch.listen(at: 0)
    watch.begin(at: 1, input: true)
    // Also if a device gave input at the same moment as far as the clock says: the mark decides.
    watch.saw(at: 1.1, mark: HandsOwnerWatch.handsMark, hidIdle: 0)
    XCTAssertFalse(watch.acted)
  }

  func testAnIdleTimeThatCannotBeReadCountsAsThePerson() {
    for idle: Double in [.nan, -1, -.infinity] {
      var watch = HandsOwnerWatch()
      watch.listen(at: 0)
      watch.begin(at: 1, input: true)
      watch.saw(at: 1.1, mark: 0, hidIdle: idle)
      XCTAssertTrue(watch.acted, "idle \(idle)")
    }
  }
}
