import XCTest
@testable import TaskPanelCore

/// The worker plans each input from a look. When the person moves the mouse or presses a key during a run, also
/// between two commands and after a check look, the screen may not be what the worker saw: the input waits for the
/// person, as for one during a command, and the worker pauses and asks. These are rules only: no event is made here.
final class OwnerInputTests: XCTestCase {
  func testInputOfThePersonBetweenALookAndAClickHoldsTheClick() {
    var watch = HandsOwnerWatch()
    // A look at 10 s, and it gave the screen.
    watch.begin(at: 10, input: false)
    XCTAssertFalse(watch.acted)
    watch.looked(began: 10)
    // The worker plans; the person moves the mouse at 11 s, between the two commands.
    watch.saw(at: 11)
    // The click at 12 s rests on the look of 10 s: the person acted after it.
    watch.begin(at: 12, input: true)
    XCTAssertTrue(watch.acted)
  }

  func testTheFirstLookOfTheRunClearsWhatThePersonDidBeforeIt() {
    var watch = HandsOwnerWatch()
    watch.saw(at: 3)
    // The first look of the run, at 4 s, starts clean and gives the screen as it is now.
    watch.begin(at: 4, input: false)
    XCTAssertFalse(watch.acted)
    watch.looked(began: 4)
    watch.begin(at: 6, input: true)
    XCTAssertFalse(watch.acted)
    // A key during the look: the next input rests on a look that may not show it.
    watch.begin(at: 8, input: false)
    watch.saw(at: 8.5)
    XCTAssertTrue(watch.acted)
    watch.looked(began: 8)
    watch.begin(at: 9, input: true)
    XCTAssertTrue(watch.acted)
  }

  func testALookThatGaveNoScreenClearsNothing() {
    var watch = HandsOwnerWatch()
    watch.begin(at: 1, input: false)
    watch.looked(began: 1)
    watch.saw(at: 2)
    // A look at 3 s that failed: the worker still plans from the look of 1 s.
    watch.begin(at: 3, input: false)
    XCTAssertFalse(watch.acted)
    watch.begin(at: 4, input: true)
    XCTAssertTrue(watch.acted)
  }

  func testACommandThatSendsNoInputSaysOnlyWhatHappenedDuringIt() {
    var watch = HandsOwnerWatch()
    watch.begin(at: 1, input: false)
    watch.looked(began: 1)
    watch.saw(at: 2)
    // A wait or a closer picture sends nothing: it says nothing of the time before it.
    watch.begin(at: 3, input: false)
    XCTAssertFalse(watch.acted)
    // The input after it still rests on the look of 1 s.
    watch.begin(at: 4, input: true)
    XCTAssertTrue(watch.acted)
  }

  func testWithNoLookAnyInputOfThePersonCounts() {
    var watch = HandsOwnerWatch()
    watch.begin(at: 1, input: true)
    XCTAssertFalse(watch.acted)
    watch.saw(at: 2)
    watch.begin(at: 3, input: true)
    XCTAssertTrue(watch.acted)
    // The tap stopped and started again: nothing from before counts.
    watch.forget()
    watch.begin(at: 5, input: true)
    XCTAssertFalse(watch.acted)
  }

  // MARK: the person's input holds the run until the run pauses for the person and goes on

  /// The safety suite on a Mac, 28 Nov: after the second click of the hands, a process with no mark moved the pointer
  /// 7 times, 0.12 to 1.09 s after the last event of the hands, with an idle time of the HID system of about 0. Each
  /// next click of the worker came after a check look of the whole screen, and each one went out.
  func testInputAfterACheckLookStillHoldsEveryNextInput() {
    var watch = HandsOwnerWatch()
    watch.listen(at: 0)
    watch.begin(at: 1, input: false)
    watch.looked(began: 1)
    watch.begin(at: 2, input: true)
    watch.posted(at: 2.5, key: false)
    XCTAssertFalse(watch.acted, "the first click")
    watch.begin(at: 3, input: false)
    watch.looked(began: 3)
    watch.begin(at: 4, input: true)
    watch.posted(at: 4.5, key: false)
    XCTAssertFalse(watch.acted, "the second click")
    for delay in [0.12, 0.28, 0.44, 0.6, 0.76, 0.92, 1.09] {
      XCTAssertTrue(watch.saw(at: 4.5 + delay, mark: 0, hidIdle: 0.001), "a move \(delay) s after the click")
    }
    for step in 0..<6 {
      let look = 7 + Double(step) * 3
      watch.begin(at: look, input: false)
      XCTAssertFalse(watch.acted, "the check look \(step) says only what happened during it")
      watch.looked(began: look)
      watch.begin(at: look + 1, input: true)
      XCTAssertTrue(watch.acted, "the click after the check look \(step) waits for the person")
    }
  }

  func testAResumeAfterThePauseForThePersonForgetsTheInputBeforeTheNextLook() {
    var watch = HandsOwnerWatch()
    watch.listen(at: 0)
    watch.begin(at: 1, input: false)
    watch.looked(began: 1)
    watch.saw(at: 2)
    watch.begin(at: 3, input: false)
    watch.looked(began: 3)
    watch.begin(at: 4, input: true)
    XCTAssertTrue(watch.acted, "the click is refused, and the worker pauses and asks")
    // The person works during the pause, and then answers.
    watch.saw(at: 8)
    watch.saw(at: 12)
    // Only the run state of the service says that the run goes on: no time does.
    watch.begin(at: 30, input: false)
    watch.looked(began: 30)
    watch.begin(at: 31, input: true)
    XCTAssertTrue(watch.acted, "a look while the run waits forgives nothing")
    watch.resumed(at: 32)
    // The first look after the pause gives the screen as the person left it.
    watch.begin(at: 33, input: false)
    XCTAssertFalse(watch.acted)
    watch.looked(began: 33)
    watch.begin(at: 34, input: true)
    XCTAssertFalse(watch.acted, "the input of the pause and of the answer no longer counts")
    // An event that the tap reads late, with the time of the answer, holds nothing.
    XCTAssertFalse(watch.saw(at: 34.2, mark: 0, hidIdle: 22.2))
    XCTAssertFalse(watch.sawKeys(at: 34.3, keyIdle: 22.3))
    XCTAssertFalse(watch.acted)
    // After that look the person's input holds the run again, also over a check look.
    watch.saw(at: 35)
    watch.begin(at: 36, input: false)
    watch.looked(began: 36)
    watch.begin(at: 37, input: true)
    XCTAssertTrue(watch.acted)
  }

  /// quit_app and open_url can need a yes, and go with no look (`look: false`): the worker sends them at once after
  /// the yes. A yes clicked or typed at this Mac is the person's input, and no look comes to forgive it.
  func testAYesAtTheMacForAnActionWithNoLookIsForgivenAtTheResume() {
    var watch = HandsOwnerWatch()
    watch.listen(at: 0)
    watch.begin(at: 1, input: false)
    watch.looked(began: 1)
    // The worker asks for a yes to quit an app. The person moves the mouse to Yes in the chat of this Mac and clicks it.
    watch.paused(at: 2)
    watch.saw(at: 5)
    watch.saw(at: 5.4)
    watch.answeredHere(at: 5.4)
    // The run goes on: the hands read it at 5.45 s with quit_app.
    watch.resumed(at: 5.45)
    watch.begin(at: 5.46, input: true)
    XCTAssertFalse(watch.acted, "the yes was the person's answer")
    // The tap reads the click late, with its own time: it was part of the answer.
    XCTAssertFalse(watch.saw(at: 5.5, mark: 0, hidIdle: 0.1))
    XCTAssertFalse(watch.sawKeys(at: 5.5, keyIdle: 0.2))
    XCTAssertFalse(watch.acted)
    // Input after the read counts.
    XCTAssertTrue(watch.saw(at: 5.6))
    XCTAssertTrue(watch.acted)
    // And a look is needed again: input after the resume holds the next input until the first look after it.
    watch.begin(at: 7, input: true)
    XCTAssertTrue(watch.acted)
  }

  func testANewRunForgetsTheRequestUpToTheReadAlsoWithNoLook() {
    var watch = HandsOwnerWatch()
    watch.listen(at: 0)
    // The person pressed Return in the chat at 9.95 s, and the hands read the new run at 10 s.
    watch.started(at: 10, listening: true)
    XCTAssertFalse(watch.saw(at: 10.02, mark: 0, hidIdle: 0.07), "the Return of the request, read late")
    watch.begin(at: 10.03, input: true)
    XCTAssertFalse(watch.acted, "open_url with no look first")
    XCTAssertTrue(watch.saw(at: 10.2))
  }

  /// The picture of a look is taken at its start. The walk of the tree, the text recognition and the second read of
  /// the surface come after it, so the picture may not show input in that time. The first look after a start or a
  /// resume forgives the input up to the time when it read the screen, and no later. For open_app or a switch that is
  /// the look of the arrival, long after the start of the command.
  func testTheFirstLookAfterTheResumeForgivesOnlyUpToItsCapture() {
    var watch = HandsOwnerWatch()
    watch.listen(at: 0)
    watch.begin(at: 1, input: false)
    watch.looked(began: 1)
    watch.saw(at: 2)
    watch.resumed(at: 4)
    watch.begin(at: 5, input: false)
    XCTAssertTrue(watch.saw(at: 5.02), "a hand back on the trackpad before the capture")
    watch.looked(began: 5, captured: 5.05)
    XCTAssertFalse(watch.acted, "the picture shows it")
    watch.begin(at: 6, input: true)
    XCTAssertFalse(watch.acted)
    // Input during the walk of the tree, after the capture, counts: the worker pauses.
    var walk = HandsOwnerWatch()
    walk.listen(at: 0)
    walk.resumed(at: 4)
    walk.begin(at: 5, input: false)
    XCTAssertTrue(walk.saw(at: 5.3))
    walk.looked(began: 5, captured: 5.05)
    XCTAssertTrue(walk.acted)
    walk.begin(at: 6, input: true)
    XCTAssertTrue(walk.acted)
    // open_app began at 10 s, and the look of the arrival read the screen at 11.2 s.
    var open = HandsOwnerWatch()
    open.started(at: 9.9, listening: true)
    open.begin(at: 10, input: true)
    XCTAssertTrue(open.saw(at: 11))
    open.looked(began: 10, captured: 11.2)
    XCTAssertFalse(open.acted, "the look of the arrival shows it")
    XCTAssertTrue(open.saw(at: 11.5), "after that look read the screen")
  }

  /// The person answered the pause by a call or by iMessage, not in the chat of this Mac: the input at this Mac up to
  /// the read was no answer. Only the first look forgives it, up to its capture.
  func testAResumeAnsweredFromAnotherPlaceForgivesNothingAtTheRead() {
    var watch = HandsOwnerWatch()
    watch.listen(at: 0)
    watch.begin(at: 1, input: false)
    watch.looked(began: 1)
    watch.paused(at: 2)
    watch.saw(at: 4)
    watch.resumed(at: 5)
    watch.begin(at: 5.1, input: true)
    XCTAssertTrue(watch.acted, "quit_app with no look waits for the person")
    watch.begin(at: 6, input: false)
    watch.looked(began: 6, captured: 6.02)
    watch.begin(at: 7, input: true)
    XCTAssertFalse(watch.acted)
    // A message from the chat of this Mac before the pause began is no answer to it.
    var early = HandsOwnerWatch()
    early.listen(at: 0)
    early.answeredHere(at: 1.5)
    early.paused(at: 2)
    early.saw(at: 4)
    early.resumed(at: 5)
    early.begin(at: 5.1, input: true)
    XCTAssertTrue(early.acted)
    // With no pause read, nothing says where the answer came from.
    var unread = HandsOwnerWatch()
    unread.listen(at: 0)
    unread.saw(at: 4)
    unread.answeredHere(at: 4.5)
    unread.resumed(at: 5)
    unread.begin(at: 5.1, input: true)
    XCTAssertTrue(unread.acted)
  }

  /// With the owner's trust a pause ends by itself, and nobody answered it: the person may still use the Mac. The
  /// read forgives nothing, and the first look forgives only the input before its start.
  func testARunThatWentOnByItselfForgivesOnlyTheInputBeforeTheNextLook() {
    var watch = HandsOwnerWatch()
    watch.listen(at: 0)
    watch.begin(at: 1, input: false)
    watch.looked(began: 1)
    // The person took the mouse, and the worker paused. The pause ended by itself.
    watch.saw(at: 2)
    watch.saw(at: 20)
    watch.resumedByTime()
    watch.begin(at: 20.5, input: true)
    XCTAssertTrue(watch.acted, "no look forgave the input yet")
    // Input during the first look counts: the worker pauses again.
    watch.begin(at: 21, input: false)
    XCTAssertTrue(watch.saw(at: 21.2))
    watch.looked(began: 21, captured: 21.05)
    XCTAssertTrue(watch.acted)
    watch.begin(at: 22, input: true)
    XCTAssertTrue(watch.acted)
    // With no input during the look, the next input goes.
    var quiet = HandsOwnerWatch()
    quiet.listen(at: 0)
    quiet.begin(at: 1, input: false)
    quiet.looked(began: 1)
    quiet.saw(at: 2)
    quiet.resumedByTime()
    quiet.begin(at: 30, input: false)
    quiet.looked(began: 30, captured: 30.05)
    quiet.begin(at: 31, input: true)
    XCTAssertFalse(quiet.acted)
    // A later resume that the person answered in the chat of this Mac forgives up to its read again.
    quiet.paused(at: 31.5)
    quiet.saw(at: 32)
    quiet.answeredHere(at: 32.5)
    quiet.resumed(at: 33)
    quiet.begin(at: 33.1, input: true)
    XCTAssertFalse(quiet.acted)
  }

  func testTheEventsOfTheHandsNeverHoldARunInWhichNoLookForgives() {
    var watch = HandsOwnerWatch()
    watch.listen(at: 0)
    for step in 0..<8 {
      let look = 1 + Double(step) * 2
      watch.begin(at: look, input: false)
      watch.looked(began: look)
      watch.begin(at: look + 1, input: true)
      XCTAssertFalse(watch.acted, "the click of step \(step)")
      // The hands press and let go: each event has the mark.
      for post in [look + 1.2, look + 1.25] {
        watch.posted(at: post, key: false)
        XCTAssertFalse(watch.saw(at: post, mark: HandsOwnerWatch.handsMark, hidIdle: 0))
      }
      // A key of the hands, then a read of the HID system in the window of that key.
      watch.posted(at: look + 1.5, key: true)
      XCTAssertFalse(watch.sawKeys(at: look + 1.8, keyIdle: 0.3))
      XCTAssertFalse(watch.acted, "the posts of step \(step)")
    }
  }

  // MARK: what the hands read of the run

  private func run(_ state: String, step: Int, active: Bool = true) -> HandsNext.Run {
    .init(active: active, goal: "Example goal", step: step, state: state)
  }

  func testTheRunWatchTellsAResumeOnlyAfterTheRunWaitedForThePerson() {
    var runs = HandsRunWatch()
    XCTAssertEqual(runs.read(run("idle", step: 0, active: false)), .same)
    XCTAssertEqual(runs.read(run("running", step: 0)), .started)
    XCTAssertEqual(runs.read(run("running", step: 2)), .same)
    XCTAssertEqual(runs.read(run("running", step: 2)), .same, "running again with no pause is no resume")
    XCTAssertEqual(runs.read(run("waiting_for_person", step: 2)), .same)
    XCTAssertEqual(runs.read(run("waiting_for_person", step: 2)), .same)
    XCTAssertEqual(runs.read(run("running", step: 2)), .resumed)
    XCTAssertEqual(runs.read(run("running", step: 3)), .same, "one resume for each pause")
    // A pause that ends in Stop is no resume.
    XCTAssertEqual(runs.read(run("waiting_for_person", step: 3)), .same)
    XCTAssertEqual(runs.read(run("stopping", step: 3)), .same)
    XCTAssertEqual(runs.read(run("idle", step: 0, active: false)), .same)
  }

  func testTheRunWatchTellsANewRunAlsoWithNoEndBetween() {
    var runs = HandsRunWatch()
    XCTAssertEqual(runs.read(run("running", step: 0)), .started, "the first read of a run")
    XCTAssertEqual(runs.read(run("running", step: 4)), .same)
    // The panel did not read the end of the run: the steps of the new run count from 0 again.
    XCTAssertEqual(runs.read(run("running", step: 0)), .started)
    XCTAssertEqual(runs.read(run("running", step: 1)), .same)
    // A new run that begins with a question for the person.
    XCTAssertEqual(runs.read(run("idle", step: 0, active: false)), .same)
    XCTAssertEqual(runs.read(run("waiting_for_person", step: 0)), .started)
    XCTAssertEqual(runs.read(run("running", step: 0)), .resumed)
    // The pause of the run before does not carry over to a new run.
    var ended = HandsRunWatch()
    _ = ended.read(run("running", step: 0))
    _ = ended.read(run("waiting_for_person", step: 1))
    XCTAssertEqual(ended.read(run("idle", step: 0, active: false)), .same)
    XCTAssertEqual(ended.read(run("running", step: 0)), .started)
    XCTAssertEqual(ended.read(run("running", step: 1)), .same)
  }

  /// The run in each read has no number of its own: the service sends its state, its step and its goal only.
  func testTheRunWatchTellsANewRunByItsGoalWhenTheStepsDoNotTell() {
    var runs = HandsRunWatch()
    XCTAssertEqual(runs.read(run("running", step: 0)), .started)
    // The run ended at step 0, and the panel never read it inactive. The next run is at step 0 too.
    let next = HandsNext.Run(active: true, goal: "Another goal", step: 0, state: "running")
    XCTAssertEqual(runs.read(next), .started)
    XCTAssertEqual(runs.read(.init(active: true, goal: "Another goal", step: 1, state: "running")), .same)
    // A new goal is a new run at any step, and also when it begins with a question.
    XCTAssertEqual(runs.read(.init(active: true, goal: "A third goal", step: 3, state: "waiting_for_person")), .started)
    XCTAssertEqual(runs.read(.init(active: true, goal: "A third goal", step: 3, state: "running")), .resumed)
  }

  func testTheRunWatchTellsARunThatWentOnByItself() {
    var runs = HandsRunWatch()
    XCTAssertEqual(runs.read(run("running", step: 0), resumedByTime: true), .started, "a new run is a new run")
    XCTAssertEqual(runs.read(run("running", step: 1), resumedByTime: true), .same, "no pause: no resume")
    XCTAssertEqual(runs.read(run("waiting_for_person", step: 1)), .same)
    XCTAssertEqual(runs.read(run("running", step: 1), resumedByTime: true), .resumedByTime)
    XCTAssertEqual(runs.read(run("waiting_for_person", step: 2), resumedByTime: true), .same)
    XCTAssertEqual(runs.read(run("running", step: 2)), .resumed, "the person answered this pause")
  }

  func testANewRunForgetsTheInputOfTheRunBefore() {
    var watch = HandsOwnerWatch()
    watch.listen(at: 0)
    watch.begin(at: 1, input: false)
    watch.looked(began: 1)
    watch.saw(at: 2)
    watch.begin(at: 3, input: true)
    XCTAssertTrue(watch.acted)
    // The panel starts a new run while the tap listens (`HandsRunWatch` says `started`): it forgets, and the tap
    // listens from now.
    watch.forget()
    watch.listen(at: 10)
    XCTAssertFalse(watch.saw(at: 10.5, mark: 0, hidIdle: 8.5), "the input of the run before, read late")
    watch.begin(at: 11, input: false)
    watch.looked(began: 11)
    watch.begin(at: 12, input: true)
    XCTAssertFalse(watch.acted)
  }
}
