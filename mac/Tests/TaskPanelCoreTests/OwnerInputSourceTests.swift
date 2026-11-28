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
    // During a command too. The worker paused for the person, and the run goes on with a new look.
    mac.watch.resumed()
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

  // MARK: the events that the hands post reset the idle time of the HID system

  /// The Mac as it was measured: an event that the hands post resets the idle time of the HID system, as input of a
  /// device does (a key went from 73.2 s to 0.3 s).
  private struct MeasuredMac {
    var watch = HandsOwnerWatch()
    var device = -150.0
    /// The hands post an event at `time`. It resets the idle time, and the tap sees it with the mark.
    mutating func hands(at time: Double, key: Bool = false) {
      device = time
      watch.posted(at: time, key: key)
      watch.saw(at: time, mark: HandsOwnerWatch.handsMark, hidIdle: 0)
    }
    @discardableResult mutating func madeByTheMac(at time: Double) -> Bool { watch.saw(at: time, mark: 0, hidIdle: time - device) }
    @discardableResult mutating func person(at time: Double, late: Double = 0) -> Bool {
      device = time
      return watch.saw(at: time + late, mark: 0, hidIdle: late)
    }
  }

  func testAnEventOfMacOSJustAfterAPostOfTheHandsIsNotThePerson() {
    var mac = MeasuredMac()
    mac.watch.listen(at: 0)
    mac.watch.begin(at: 1, input: true)
    // The hands click at 1.5 s, and macOS makes an event for the click 30 ms later, with no mark.
    mac.hands(at: 1.5)
    XCTAssertFalse(mac.madeByTheMac(at: 1.53))
    XCTAssertFalse(mac.watch.acted, "a click of the hands, then an event of macOS")
    // A key of the hands, and an event of macOS that the tap reads late but within the slack of the key.
    mac.hands(at: 2.0, key: true)
    XCTAssertFalse(mac.madeByTheMac(at: 2.4))
    XCTAssertFalse(mac.watch.acted, "a key of the hands, then an event of macOS")
    // The next command, which rests on a look after the posts, starts clean too.
    mac.watch.begin(at: 3, input: false)
    mac.watch.looked(began: 3)
    mac.watch.begin(at: 4, input: true)
    XCTAssertFalse(mac.watch.acted)
  }

  func testRealInputAfterThePostsOfTheHandsIsThePerson() {
    var mac = MeasuredMac()
    mac.watch.listen(at: 0)
    mac.watch.begin(at: 1, input: true)
    mac.hands(at: 1.5)
    mac.madeByTheMac(at: 1.53)
    XCTAssertFalse(mac.watch.acted)
    // The person moves the mouse at 2 s, well after the last post of the hands.
    XCTAssertTrue(mac.person(at: 2.0))
    XCTAssertTrue(mac.watch.acted)
    // Read late, the input keeps its own time and still counts.
    var late = MeasuredMac()
    late.watch.listen(at: 0)
    late.watch.begin(at: 1, input: true)
    late.hands(at: 1.2)
    XCTAssertTrue(late.person(at: 1.6, late: 0.5))
    XCTAssertTrue(late.watch.acted)
  }

  func testTheSlackOfAPostCountsOnBothSides() {
    // The HID system can take the posted event a moment before the clock is read after the post.
    var watch = HandsOwnerWatch()
    watch.listen(at: 0)
    watch.begin(at: 1, input: true)
    watch.posted(at: 2.0, key: false)
    XCTAssertFalse(watch.saw(at: 2.05, mark: 0, hidIdle: 0.1), "1.95 s: just before the post")
    XCTAssertFalse(watch.saw(at: 2.09, mark: 0, hidIdle: 0), "2.09 s: in the slack")
    XCTAssertFalse(watch.acted)
    XCTAssertTrue(watch.saw(at: 2.2, mark: 0, hidIdle: 0), "2.2 s: after the slack")
    // Forgetting what the tap saw keeps the posts: they still reset the idle time.
    var kept = HandsOwnerWatch()
    kept.listen(at: 0)
    kept.posted(at: 5, key: false)
    kept.forget()
    kept.listen(at: 4.9)
    kept.begin(at: 4.95, input: true)
    XCTAssertFalse(kept.saw(at: 5.05, mark: 0, hidIdle: 0.04))
    XCTAssertFalse(kept.acted)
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
