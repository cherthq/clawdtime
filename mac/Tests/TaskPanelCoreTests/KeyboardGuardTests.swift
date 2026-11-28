import XCTest
@testable import TaskPanelCore

/// Secure Event Input, decided by where the keys go. While any app guards the keyboard the tap of the hands sees no
/// key. Keys of the hands never go then, whoever guards it. Other input waits when the keys go to the app that guards
/// it: the app in front, the app of the focused element, ClawdTime, or an app that cannot be told. An app away from the
/// front and the focus that keeps the guard on (a leak) does not hold that input back.
/// These are rules only: nothing here reads the Mac.
final class KeyboardGuardTests: XCTestCase {
  private let own: Int32 = 900
  private let terminal = KeyboardGuard.App(pid: 310, bundleID: "com.example.Terminal")
  private let browser = KeyboardGuard.App(pid: 412, bundleID: "com.example.Browser")

  // MARK: the decision

  func testWithNoGuardTheKeyboardIsFree() {
    XCTAssertEqual(KeyboardGuard.state(secureInput: false, holder: browser, front: terminal, focused: .app(terminal), ownPID: own), .off)
    XCTAssertEqual(KeyboardGuard.state(secureInput: false, holder: nil, front: nil, focused: .unknown, ownPID: own), .off)
    XCTAssertFalse(KeyboardGuard.off.guarded)
  }

  func testTheAppInFrontThatGuardsTheKeyboardHoldsTheHands() {
    XCTAssertEqual(KeyboardGuard.state(secureInput: true, holder: browser, front: browser, focused: .app(browser), ownPID: own), .front)
    XCTAssertTrue(KeyboardGuard.front.guarded)
    // A helper of the app in front, by its bundle identifier, counts as the app in front.
    let helper = KeyboardGuard.App(pid: 413, bundleID: "com.example.Browser.helper")
    XCTAssertEqual(KeyboardGuard.state(secureInput: true, holder: helper, front: browser, focused: .app(browser), ownPID: own), .front)
    // Another app whose identifier only starts with the same letters is not a helper.
    let other = KeyboardGuard.App(pid: 414, bundleID: "com.example.BrowserTools")
    XCTAssertEqual(KeyboardGuard.state(secureInput: true, holder: other, front: browser, focused: .app(browser), ownPID: own), .leaked)
  }

  func testAnAppInTheBackgroundThatKeepsTheGuardIsALeak() {
    // The Mac of the report: a browser in the background held the guard for days, and a terminal was in front.
    XCTAssertEqual(KeyboardGuard.state(secureInput: true, holder: browser, front: terminal, focused: .app(terminal), ownPID: own), .leaked)
    XCTAssertFalse(KeyboardGuard.leaked.guarded)
    let bare = KeyboardGuard.App(pid: 412, bundleID: nil)
    XCTAssertEqual(KeyboardGuard.state(secureInput: true, holder: bare, front: terminal, focused: .app(terminal), ownPID: own), .leaked)
  }

  func testClawdTimeThatGuardsTheKeyboardHoldsTheHands() {
    let panel = KeyboardGuard.App(pid: own, bundleID: "com.example.Panel")
    XCTAssertEqual(KeyboardGuard.state(secureInput: true, holder: panel, front: terminal, focused: .app(terminal), ownPID: own), .own)
    XCTAssertTrue(KeyboardGuard.own.guarded)
  }

  func testAHolderOrAFrontThatCannotBeToldHoldsTheHands() {
    XCTAssertEqual(KeyboardGuard.state(secureInput: true, holder: nil, front: terminal, focused: .app(terminal), ownPID: own), .unknown)
    XCTAssertEqual(KeyboardGuard.state(secureInput: true, holder: .init(pid: 0, bundleID: nil), front: terminal, focused: .app(terminal), ownPID: own), .unknown)
    XCTAssertEqual(KeyboardGuard.state(secureInput: true, holder: browser, front: nil, focused: .unknown, ownPID: own), .unknown)
    XCTAssertTrue(KeyboardGuard.unknown.guarded)
  }

  func testAHolderWithTheFocusedElementHoldsTheHandsAlsoWhenItIsNotInFront() {
    // A panel that does not come to the front, such as a launcher or the quick panel of a password manager, has the keys.
    let panel = KeyboardGuard.App(pid: 520, bundleID: "com.example.QuickPanel")
    XCTAssertEqual(KeyboardGuard.state(secureInput: true, holder: panel, front: terminal, focused: .app(panel), ownPID: own), .front)
    // A password prompt of the system runs in a process of its own, and is not the app in front.
    let agent = KeyboardGuard.App(pid: 530, bundleID: "com.example.PasswordAgent")
    XCTAssertEqual(KeyboardGuard.state(secureInput: true, holder: agent, front: browser, focused: .app(agent), ownPID: own), .front)
    // The process of the focused element alone is enough.
    XCTAssertEqual(KeyboardGuard.state(secureInput: true, holder: agent, front: browser, focused: .app(.init(pid: 530, bundleID: nil)), ownPID: own), .front)
    // A helper of the app of the focused element counts as that app.
    let helper = KeyboardGuard.App(pid: 521, bundleID: "com.example.QuickPanel.helper")
    XCTAssertEqual(KeyboardGuard.state(secureInput: true, holder: helper, front: terminal, focused: .app(panel), ownPID: own), .front)
    // The holder is the app in front, and the focus is in another app: the keyboard is still guarded.
    XCTAssertEqual(KeyboardGuard.state(secureInput: true, holder: terminal, front: terminal, focused: .app(panel), ownPID: own), .front)
  }

  func testAFocusedElementThatCannotBeToldHoldsTheHands() {
    XCTAssertEqual(KeyboardGuard.state(secureInput: true, holder: browser, front: terminal, focused: .unknown, ownPID: own), .unknown)
    XCTAssertEqual(KeyboardGuard.state(secureInput: true, holder: browser, front: terminal, focused: .app(.init(pid: 0, bundleID: nil)), ownPID: own), .unknown)
  }

  func testWithNoFocusedElementTheFocusedAppDecides() {
    // The Mac of the second report: a terminal in front shows no focused element, and a browser in the background
    // keeps the guard. The app that has the keyboard focus is the terminal: the guard leaked.
    XCTAssertEqual(KeyboardGuard.state(secureInput: true, holder: browser, front: terminal, focused: .noElement, focusedApp: terminal,
                                       ownPID: own), .leaked)
    // A panel that does not come to the front has the keyboard focus, and it guards the keyboard.
    let panel = KeyboardGuard.App(pid: 520, bundleID: "com.example.QuickPanel")
    XCTAssertEqual(KeyboardGuard.state(secureInput: true, holder: panel, front: terminal, focused: .noElement, focusedApp: panel, ownPID: own), .front)
    // A helper of the focused app counts as that app.
    let helper = KeyboardGuard.App(pid: 521, bundleID: "com.example.QuickPanel.helper")
    XCTAssertEqual(KeyboardGuard.state(secureInput: true, holder: helper, front: terminal, focused: .noElement, focusedApp: panel, ownPID: own), .front)
  }

  func testOnlyAnAnswerOfNoFocusedElementLetsTheFocusedAppDecide() {
    // The read of the focused element timed out or failed: where the keys go cannot be told, and the focused app does
    // not stand for the element. The guard holds.
    XCTAssertEqual(KeyboardGuard.state(secureInput: true, holder: browser, front: terminal, focused: .unknown, focusedApp: terminal,
                                       ownPID: own), .unknown)
    XCTAssertEqual(KeyboardGuard.state(secureInput: true, holder: browser, front: terminal, focused: .app(.init(pid: 0, bundleID: nil)),
                                       focusedApp: terminal, ownPID: own), .unknown)
    // macOS answers that no element has the keyboard (kAXErrorNoValue), or that the attribute is not there
    // (kAXErrorAttributeUnsupported). Only then the focused app decides.
    XCTAssertEqual(KeyboardGuard.Focus(axError: KeyboardGuard.Focus.noValue, app: nil), .noElement)
    XCTAssertEqual(KeyboardGuard.Focus(axError: KeyboardGuard.Focus.attributeUnsupported, app: nil), .noElement)
    XCTAssertEqual(KeyboardGuard.Focus.noValue, -25212)
    XCTAssertEqual(KeyboardGuard.Focus.attributeUnsupported, -25205)
    // A timeout (kAXErrorCannotComplete), a failure, an element that is gone, Accessibility off, a bad argument.
    for error: Int32 in [-25204, -25200, -25202, -25211, -25201] {
      XCTAssertEqual(KeyboardGuard.Focus(axError: error, app: nil), .unknown, "error \(error)")
      XCTAssertEqual(KeyboardGuard.Focus(axError: error, app: terminal), .unknown, "error \(error) with a process")
    }
    // An answer with an element: its process decides, and an element with no process is no answer.
    XCTAssertEqual(KeyboardGuard.Focus(axError: 0, app: terminal), .app(terminal))
    XCTAssertEqual(KeyboardGuard.Focus(axError: 0, app: nil), .unknown)
    XCTAssertEqual(KeyboardGuard.Focus(axError: 0, app: .init(pid: 0, bundleID: nil)), .unknown)
  }

  func testTheHolderThatIsTheFocusedElementOrTheFocusedAppHoldsTheHands() {
    let panel = KeyboardGuard.App(pid: 520, bundleID: "com.example.QuickPanel")
    // The focused element is in the panel, and the focused app is the terminal: the holder is the panel.
    XCTAssertEqual(KeyboardGuard.state(secureInput: true, holder: panel, front: browser, focused: .app(panel), focusedApp: terminal,
                                       ownPID: own), .front)
    // The focused element is in the terminal, and the focused app is the panel: the holder is the panel.
    XCTAssertEqual(KeyboardGuard.state(secureInput: true, holder: panel, front: browser, focused: .app(terminal), focusedApp: panel,
                                       ownPID: own), .front)
    // The holder is neither of them, nor the app in front: a leak.
    let other = KeyboardGuard.App(pid: 600, bundleID: "com.example.Vault")
    XCTAssertEqual(KeyboardGuard.state(secureInput: true, holder: other, front: browser, focused: .app(terminal), focusedApp: panel,
                                       ownPID: own), .leaked)
  }

  func testWithNeitherAFocusedElementNorAFocusedAppTheGuardIsUnknown() {
    XCTAssertEqual(KeyboardGuard.state(secureInput: true, holder: browser, front: terminal, focused: .noElement, focusedApp: nil, ownPID: own), .unknown)
    XCTAssertEqual(KeyboardGuard.state(secureInput: true, holder: browser, front: terminal, focused: .noElement,
                                       focusedApp: .init(pid: 0, bundleID: nil), ownPID: own), .unknown)
    // A focused app does not stand for an app in front that cannot be told.
    XCTAssertEqual(KeyboardGuard.state(secureInput: true, holder: browser, front: nil, focused: .noElement, focusedApp: terminal, ownPID: own), .unknown)
  }

  func testOnlyAHolderAwayFromTheFrontAndTheFocusIsALeak() {
    XCTAssertEqual(KeyboardGuard.state(secureInput: true, holder: browser, front: terminal, focused: .app(terminal), ownPID: own), .leaked)
    // The front and the focus are in two apps, and the holder is in neither.
    let panel = KeyboardGuard.App(pid: 520, bundleID: "com.example.QuickPanel")
    XCTAssertEqual(KeyboardGuard.state(secureInput: true, holder: browser, front: terminal, focused: .app(panel), ownPID: own), .leaked)
  }

  // MARK: what the guard holds back

  func testKeysWaitForAnyGuardAndOtherInputOnlyForAGuardedKeyboard() {
    for state in KeyboardGuard.allCases {
      XCTAssertEqual(state.holdsBack(keys: true), state != .off, "keys, \(state)")
      XCTAssertEqual(state.holdsBack(keys: false), state.guarded, "other input, \(state)")
    }
    // In a leak the tap sees no key, and a field may still get the keys: typed text, keys and paste wait.
    XCTAssertTrue(KeyboardGuard.leaked.holdsBack(keys: true))
    XCTAssertFalse(KeyboardGuard.leaked.holdsBack(keys: false))
  }

  func testTheCommandsThatSendKeys() {
    let keys: [HandCommand] = [.type(text: "a"), .key(combo: "cmd+v"), .key(combo: "return"), .switchPreviousApp,
                               .switchDesktop(direction: .left)]
    for command in keys { XCTAssertTrue(command.sendsKeys, command.kind) }
    let other: [HandCommand] = [.observe(image: true, elements: true), .move(x: 1, y: 1),
                                .click(x: 1, y: 1, button: .left, count: 1), .drag(fromX: 1, fromY: 1, toX: 2, toY: 2),
                                .scroll(x: 1, y: 1, dx: 0, dy: 2), .openApp(name: "Calculator"),
                                .openURL(url: "https://example.com"), .quitApp(name: "Calculator"), .wait(ms: 10),
                                .zoom(x: 0, y: 0, w: 10, h: 10, width: 10, height: 10)]
    for command in other { XCTAssertFalse(command.sendsKeys, command.kind) }
  }

  // MARK: a transition

  private let transitions: [HandCommand] = [.openApp(name: "Calculator"), .openApp(name: "Calculator", window: "Main"),
                                            .openURL(url: "https://shop.example"), .quitApp(name: "Calculator"),
                                            .switchDesktop(direction: .left), .switchPreviousApp]
  private let inputs: [HandCommand] = [.move(x: 1, y: 1), .click(x: 1, y: 1, button: .left, count: 1),
                                       .drag(fromX: 1, fromY: 1, toX: 2, toY: 2), .scroll(x: 1, y: 1, dx: 0, dy: 2),
                                       .type(text: "a"), .key(combo: "cmd+v"), .observe(image: true, elements: true),
                                       .wait(ms: 10), .zoom(x: 0, y: 0, w: 10, h: 10, width: 10, height: 10)]

  func testTheCommandsThatAreTransitions() {
    for command in transitions { XCTAssertTrue(command.isTransition, command.kind) }
    for command in inputs { XCTAssertFalse(command.isTransition, command.kind) }
  }

  func testATransitionReadsTheGuardOfTheKeyboardAtItsStartOnly() {
    // The Mac of the second report: Calculator came forward with no focused element in the middle of open_app, and
    // the guard that the hands read then made the result unknown. The guard holds a transition back at its start,
    // where a refusal is clean and nothing is done. During it the app that comes forward moves the keyboard.
    for command in transitions {
      XCTAssertTrue(HandsGate.guardCounts(command, begun: false), command.kind)
      XCTAssertFalse(HandsGate.guardCounts(command, begun: true), command.kind)
    }
    // Every other command reads the guard before each event, at its start and during it.
    for command in inputs {
      XCTAssertTrue(HandsGate.guardCounts(command, begun: false), command.kind)
      XCTAssertTrue(HandsGate.guardCounts(command, begun: true), command.kind)
    }
  }

  /// The guided cursor says the label of a transition, and the last check reads the service. That takes a moment, and
  /// an app can guard the keyboard in it. So the guard counts in that last check, where a refusal is still clean, and
  /// leaves the checks only right before the effect: the app comes forward, the address opens, the app is told to
  /// quit, or the shortcut of the switch goes.
  @MainActor func testATransitionReadsTheGuardOfTheKeyboardUntilRightBeforeItsEffect() async {
    for command in transitions {
      var steps: [String] = []
      var counts = true
      var guardOn = true
      func run() async -> Result<Int, HandError> {
        await HandsGate.transition(
          say: { steps.append("say \(counts)") },
          check: { steps.append("check \(counts)"); return counts && guardOn ? .refused : nil },
          leaveGuard: { counts = HandsGate.guardCounts(command, begun: true) },
          effect: { steps.append("effect \(counts)"); return .success(1) })
      }
      // An app guards the keyboard during the glide: the last check refuses, and nothing is done.
      let held = await run()
      XCTAssertEqual(held, .failure(.refused), command.kind)
      XCTAssertEqual(steps, ["say true", "check true"], command.kind)
      // No guard: the guard leaves the checks right before the effect, and the checks during it.
      steps = []; counts = true; guardOn = false
      let done = await run()
      XCTAssertEqual(done, .success(1), command.kind)
      XCTAssertEqual(steps, ["say true", "check true", "effect false"], command.kind)
    }
  }

  // MARK: the holder in the IORegistry

  func testTheHolderIsReadFromTheEntryOfThisConsoleSession() {
    let users: [[String: Any]] = [
      ["kCGSSessionIDKey": 257, "kCGSSessionUserIDKey": 502, "kCGSSessionOnConsoleKey": false, "kCGSSessionSecureInputPID": 77],
      ["kCGSSessionIDKey": 256, "kCGSSessionUserIDKey": 501, "kCGSSessionOnConsoleKey": true, "kCGSSessionSecureInputPID": 412],
    ]
    XCTAssertEqual(KeyboardGuard.holderPID(consoleUsers: users, sessionID: 256, userID: 501), 412)
    XCTAssertEqual(KeyboardGuard.holderPID(consoleUsers: users, sessionID: 257, userID: 501), 77)
    // With no session number: the entry of this user on the console.
    XCTAssertEqual(KeyboardGuard.holderPID(consoleUsers: users, sessionID: nil, userID: 501), 412)
    XCTAssertNil(KeyboardGuard.holderPID(consoleUsers: users, sessionID: nil, userID: 502))
    XCTAssertNil(KeyboardGuard.holderPID(consoleUsers: users, sessionID: 999, userID: 501))
    XCTAssertNil(KeyboardGuard.holderPID(consoleUsers: users, sessionID: nil, userID: nil))
    // Entries with no session number: the entry of this user on the console.
    let plain: [[String: Any]] = [["kCGSSessionUserIDKey": 501, "kCGSSessionOnConsoleKey": true, "kCGSSessionSecureInputPID": 412]]
    XCTAssertEqual(KeyboardGuard.holderPID(consoleUsers: plain, sessionID: 256, userID: 501), 412)
  }

  func testAnEntryWithNoHolderOrTwoEntriesGiveNoHolder() {
    XCTAssertNil(KeyboardGuard.holderPID(consoleUsers: [], sessionID: 256, userID: 501))
    XCTAssertNil(KeyboardGuard.holderPID(consoleUsers: [["kCGSSessionIDKey": 256]], sessionID: 256, userID: 501))
    XCTAssertNil(KeyboardGuard.holderPID(consoleUsers: [["kCGSSessionIDKey": 256, "kCGSSessionSecureInputPID": 0]], sessionID: 256, userID: 501))
    XCTAssertNil(KeyboardGuard.holderPID(consoleUsers: [["kCGSSessionIDKey": 256, "kCGSSessionSecureInputPID": "412"]], sessionID: 256, userID: 501))
    let twice: [[String: Any]] = [["kCGSSessionIDKey": 256, "kCGSSessionSecureInputPID": 412],
                                  ["kCGSSessionIDKey": 256, "kCGSSessionSecureInputPID": 413]]
    XCTAssertNil(KeyboardGuard.holderPID(consoleUsers: twice, sessionID: 256, userID: 501))
  }

  // MARK: keys that the tap cannot see

  func testTheLastKeyIsTheNewerOfAKeyDownAndAModifier() {
    XCTAssertEqual(KeyboardGuard.keyIdle(keyDown: 700, flagsChanged: 3), 3)
    XCTAssertEqual(KeyboardGuard.keyIdle(keyDown: 0.2, flagsChanged: 900), 0.2)
    XCTAssertEqual(KeyboardGuard.keyIdle(keyDown: .infinity, flagsChanged: 5), 5)
    XCTAssertNil(KeyboardGuard.keyIdle(keyDown: .nan, flagsChanged: -1))
  }

  func testInALeakTheOldKeysOfTheGuardHoldNothing() {
    var watch = HandsOwnerWatch()
    watch.listen(at: 1000)
    // The last key went down 700 s ago, long before the tap listened.
    XCTAssertFalse(watch.sawKeys(at: 1000.5, keyIdle: 700))
    watch.begin(at: 1001, input: false)
    watch.looked(began: 1001)
    watch.begin(at: 1010, input: true)
    XCTAssertFalse(watch.sawKeys(at: 1010, keyIdle: 710))
    XCTAssertFalse(watch.acted, "open_app: nobody pressed a key")
    XCTAssertFalse(watch.sawKeys(at: 1011, keyIdle: nil))
    XCTAssertFalse(watch.acted)
  }

  func testInALeakAKeyAfterTheCommandBeganHoldsTheInput() {
    var watch = HandsOwnerWatch()
    watch.listen(at: 0)
    watch.begin(at: 1, input: false)
    watch.looked(began: 1)
    watch.begin(at: 10, input: true)
    XCTAssertFalse(watch.sawKeys(at: 10, keyIdle: 20))
    // The person presses a key during the command: the next check reads it.
    XCTAssertTrue(watch.sawKeys(at: 10.6, keyIdle: 0.2))
    XCTAssertTrue(watch.acted)
    // The slack of the tap holds here too: a key just before the start counts for the person.
    var late = HandsOwnerWatch()
    late.listen(at: 0)
    late.begin(at: 10, input: false)
    XCTAssertTrue(late.sawKeys(at: 10.3, keyIdle: 0.35))
    XCTAssertTrue(late.acted)
  }

  func testInALeakAKeyAfterTheLookHoldsTheNextInputAlsoWhenTheReadComesLate() {
    var watch = HandsOwnerWatch()
    watch.listen(at: 0)
    watch.begin(at: 1, input: false)
    watch.looked(began: 1)
    // A key at 4 s, after the look and before the command. The first read comes after the command began.
    watch.begin(at: 10, input: true)
    XCTAssertTrue(watch.sawKeys(at: 10.1, keyIdle: 6.1))
    XCTAssertTrue(watch.acted)
    // A command that sends nothing (a look) counts only what happened during it.
    var look = HandsOwnerWatch()
    look.listen(at: 0)
    look.begin(at: 1, input: false)
    look.looked(began: 1)
    look.begin(at: 10, input: false)
    XCTAssertFalse(look.sawKeys(at: 10.1, keyIdle: 6.1))
    XCTAssertFalse(look.acted)
    // A key before the look does not hold the input that rests on that look.
    var before = HandsOwnerWatch()
    before.listen(at: 0)
    before.sawKeys(at: 0.9, keyIdle: 0.4)
    before.begin(at: 1, input: false)
    before.looked(began: 1)
    before.begin(at: 10, input: true)
    XCTAssertFalse(before.sawKeys(at: 10.1, keyIdle: 9.6))
    XCTAssertFalse(before.acted)
  }

  func testAKeyThatTheHandsPostedIsNotThePersons() {
    // A posted key resets the idle time of the HID system as a key of the keyboard does.
    XCTAssertEqual(HandsOwnerWatch.ownKeyWindow, 0.5)
    var watch = HandsOwnerWatch()
    watch.listen(at: 0)
    watch.begin(at: 1, input: false)
    watch.looked(began: 1)
    // The hands type at 5 s. A Tab moves the keyboard to a password field, and the guard comes on.
    watch.begin(at: 5, input: true)
    watch.posted(at: 5.0, key: true)
    watch.posted(at: 5.2, key: true)
    // The next checks read the HID system: its last key is the last key of the hands.
    XCTAssertFalse(watch.sawKeys(at: 5.6, keyIdle: 0.4))
    XCTAssertFalse(watch.sawKeys(at: 6.0, keyIdle: 0.35), "0.45 s after the key of the hands")
    XCTAssertFalse(watch.acted)
    watch.begin(at: 7, input: true)
    XCTAssertFalse(watch.acted, "the next input rests on the same look")
    // A key of the person after that window counts.
    XCTAssertTrue(watch.sawKeys(at: 7.6, keyIdle: 0.1))
    XCTAssertTrue(watch.acted)
    // A mouse event of the hands is no key: it does not hide a key of the person.
    var mouse = HandsOwnerWatch()
    mouse.listen(at: 0)
    mouse.begin(at: 1, input: true)
    mouse.posted(at: 2.0, key: false)
    XCTAssertTrue(mouse.sawKeys(at: 2.2, keyIdle: 0.1))
  }

  func testAKeyBeforeTheFirstLookIsNotThePersonsAndAKeyBetweenTwoLooksIs() {
    var watch = HandsOwnerWatch()
    watch.listen(at: 0)
    watch.begin(at: 1, input: false)
    watch.looked(began: 1)
    watch.begin(at: 4, input: false)
    watch.looked(began: 4)
    watch.begin(at: 9, input: true)
    // A key at 0.5 s, before the first look of the run: the person sent the request.
    XCTAssertFalse(watch.sawKeys(at: 9.05, keyIdle: 8.55))
    XCTAssertFalse(watch.acted)
    // A key at 2 s, between the two looks: the check look at 4 s does not forgive it.
    XCTAssertTrue(watch.sawKeys(at: 9.1, keyIdle: 7.1))
    XCTAssertTrue(watch.acted)
    // After a pause for the person, the first look forgives the keys before it.
    watch.resumed(at: 10)
    watch.begin(at: 12, input: false)
    watch.looked(began: 12)
    watch.begin(at: 13, input: true)
    XCTAssertFalse(watch.sawKeys(at: 13.1, keyIdle: 2.1), "a key at 11 s, in the pause")
    XCTAssertFalse(watch.acted)
    XCTAssertTrue(watch.sawKeys(at: 13.2, keyIdle: 0.7), "a key at 12.5 s, after that look")
    XCTAssertTrue(watch.acted)
  }

  /// After a command the presentation can stop its heartbeat, and no check runs until the next command. The poll of
  /// Escape still runs every 0.1 s while the tap listens, and it reads the keys while the guard is on.
  func testKeysUnderAGuardBetweenTwoCommandsHoldTheNextInputAlsoWhenTheGuardIsOffAgain() {
    var watch = HandsOwnerWatch()
    watch.listen(at: 0)
    watch.begin(at: 1, input: false)
    watch.looked(began: 1)
    watch.begin(at: 2, input: true)
    XCTAssertFalse(watch.acted)
    // A password field takes the keyboard at 3 s. The last key went down before the run: it does not count.
    XCTAssertFalse(watch.poll(at: 3.0, secureInput: true, keyIdle: { 40 }))
    // The person types at 3.5 s, and the field closes at 4 s.
    XCTAssertTrue(watch.poll(at: 3.6, secureInput: true, keyIdle: { 0.1 }))
    XCTAssertFalse(watch.poll(at: 4.1, secureInput: false, keyIdle: { 0.6 }), "the tap sees the keys again")
    // The next command: its check reads the HID system once more, as the guard was on since the last check.
    XCTAssertTrue(watch.readsHiddenKeys(secureInput: false))
    watch.sawKeys(at: 6, keyIdle: 2.5)
    watch.begin(at: 6, input: true)
    XCTAssertTrue(watch.acted, "the keys under the guard hold the next input")
    // With no key under the guard, the next input goes.
    var quiet = HandsOwnerWatch()
    quiet.listen(at: 0)
    quiet.begin(at: 1, input: false)
    quiet.looked(began: 1)
    XCTAssertFalse(quiet.poll(at: 3.0, secureInput: true, keyIdle: { 40 }))
    quiet.begin(at: 6, input: true)
    XCTAssertFalse(quiet.acted)
  }

  func testTheHIDSystemIsReadWhileTheTapIsBlindAndOnceAfter() {
    var watch = HandsOwnerWatch()
    XCTAssertFalse(watch.readsHiddenKeys(secureInput: false))
    XCTAssertTrue(watch.readsHiddenKeys(secureInput: true))
    XCTAssertTrue(watch.readsHiddenKeys(secureInput: true))
    // The guard turned off: the first check still reads, for the keys typed while the tap was blind.
    XCTAssertTrue(watch.readsHiddenKeys(secureInput: false))
    XCTAssertFalse(watch.readsHiddenKeys(secureInput: false))
    // A tap that stopped listening forgets that it was blind.
    XCTAssertTrue(watch.readsHiddenKeys(secureInput: true))
    watch.forget()
    XCTAssertFalse(watch.readsHiddenKeys(secureInput: false))
  }

  func testKeysTypedWhileTheTapWasBlindCountAfterTheGuardDrops() {
    var watch = HandsOwnerWatch()
    watch.listen(at: 0)
    watch.begin(at: 1, input: false)
    watch.looked(began: 1)
    watch.begin(at: 2, input: false)
    // The guard is on at the check of 2 s, and no key went down yet.
    XCTAssertTrue(watch.readsHiddenKeys(secureInput: true))
    XCTAssertFalse(watch.sawKeys(at: 2, keyIdle: 30))
    // The person types at 3 s, the guard drops at 3.5 s, and the next check comes at 4 s.
    let reads = watch.readsHiddenKeys(secureInput: false)
    XCTAssertTrue(reads)
    if reads { watch.sawKeys(at: 4, keyIdle: 1) }
    XCTAssertTrue(watch.acted)
  }

  // MARK: Escape held while the tap is blind

  func testEscapeHeldWhileTheTapIsBlindStopsAfterTheHoldOfTheTap() {
    XCTAssertEqual(HandsGate.escapeHold, 0.6)
    XCTAssertEqual(HandsGate.escapePoll, 0.1)
    var hold = EscapeHoldWatch()
    XCTAssertFalse(hold.poll(at: 10.0, down: true))
    XCTAssertFalse(hold.poll(at: 10.3, down: true))
    XCTAssertFalse(hold.poll(at: 10.59, down: true))
    XCTAssertTrue(hold.poll(at: 10.61, down: true))
    // Once for each hold.
    XCTAssertFalse(hold.poll(at: 10.7, down: true))
    XCTAssertFalse(hold.poll(at: 12.0, down: true))
    // Short presses do not stop the work.
    XCTAssertFalse(hold.poll(at: 12.1, down: false))
    XCTAssertFalse(hold.poll(at: 12.2, down: true))
    XCTAssertFalse(hold.poll(at: 12.6, down: false))
    XCTAssertFalse(hold.poll(at: 12.7, down: true))
    XCTAssertFalse(hold.poll(at: 13.2, down: true))
    XCTAssertTrue(hold.poll(at: 13.31, down: true))
    // When the guard drops, the tap reads Escape again: the hold starts from the beginning.
    var cut = EscapeHoldWatch()
    XCTAssertFalse(cut.poll(at: 1.0, down: true))
    cut.reset()
    XCTAssertFalse(cut.poll(at: 1.65, down: true))
    XCTAssertTrue(cut.poll(at: 2.3, down: true))
  }

  // MARK: typing

  func testAPasswordFieldIsWhatTheTreeSaysOrAnyGuard() {
    // The tree says that the field is a password field: always secure.
    for state in KeyboardGuard.allCases { XCTAssertTrue(KeyboardGuard.focusIsSecure(tree: true, keyboard: state), "\(state)") }
    // The tree says that it is not: any guard still blocks the keys, a leak too.
    XCTAssertFalse(KeyboardGuard.focusIsSecure(tree: false, keyboard: .off))
    XCTAssertTrue(KeyboardGuard.focusIsSecure(tree: false, keyboard: .leaked))
    XCTAssertTrue(KeyboardGuard.focusIsSecure(tree: false, keyboard: .front))
    XCTAssertTrue(KeyboardGuard.focusIsSecure(tree: false, keyboard: .own))
    XCTAssertTrue(KeyboardGuard.focusIsSecure(tree: false, keyboard: .unknown))
    // The tree cannot tell: any guard blocks the keys, a leak too.
    XCTAssertFalse(KeyboardGuard.focusIsSecure(tree: nil, keyboard: .off))
    XCTAssertTrue(KeyboardGuard.focusIsSecure(tree: nil, keyboard: .leaked))
    XCTAssertTrue(KeyboardGuard.focusIsSecure(tree: nil, keyboard: .front))
  }

  // MARK: what the person and the worker hear

  func testTheBarNamesTheAppThatGuardsTheKeyboardAndWhatToDo() {
    XCTAssertEqual(KeyboardGuard.detail(.front, holderName: "Example Browser"),
                   "Example Browser guards the keyboard for a password field. Click outside that field in Example Browser, then ask me again.")
    XCTAssertEqual(KeyboardGuard.detail(.leaked, holderName: "Example Vault"),
                   "Example Vault guards the keyboard for a password field. Click outside that field in Example Vault, then ask me again.")
    XCTAssertEqual(KeyboardGuard.detail(.unknown, holderName: nil),
                   "macOS guards the keyboard for a password field. Click outside that field, then ask me again.")
    XCTAssertEqual(KeyboardGuard.detail(.own, holderName: "Example Panel"),
                   "ClawdTime guards the keyboard for a password field. Click outside that field in ClawdTime, then ask me again.")
    for state in KeyboardGuard.allCases {
      for name in ["Example Browser", nil] as [String?] {
        let text = KeyboardGuard.detail(state, holderName: name)
        XCTAssertFalse(text.lowercased().contains("mouse"), text)
        XCTAssertFalse(text.lowercased().contains("quit"), text)
        XCTAssertFalse(text.contains("\u{2014}") || text.contains("\u{2013}"), text)
      }
    }
  }

  func testTheHeaderSaysTheGuardAndTheNameOfTheAppOnly() {
    XCTAssertEqual(KeyboardGuard.header, "X-ClawdTime-Hands-Keyboard")
    XCTAssertEqual(KeyboardGuard.headerValue(.front, holderName: "Example Browser"), "guard=front;holder=Example%20Browser")
    XCTAssertEqual(KeyboardGuard.headerValue(.unknown, holderName: nil), "guard=unknown")
    // ClawdTime needs no name.
    XCTAssertEqual(KeyboardGuard.headerValue(.own, holderName: "ClawdTime"), "guard=own")
    // A free keyboard holds nothing back, so it goes with no header.
    XCTAssertNil(KeyboardGuard.headerValue(.off, holderName: "Example Browser"))
    // In a leak only keys wait, and the header names the app that keeps the guard.
    XCTAssertEqual(KeyboardGuard.headerValue(.leaked, holderName: "Example Vault"), "guard=leaked;holder=Example%20Vault")
    // A name in another script goes as ASCII, and control characters do not go.
    XCTAssertEqual(KeyboardGuard.headerValue(.front, holderName: "Café\nApp"), "guard=front;holder=Caf%C3%A9%20App")
    let long = KeyboardGuard.headerValue(.front, holderName: String(repeating: "A", count: 300)) ?? ""
    XCTAssertEqual(long, "guard=front;holder=" + String(repeating: "A", count: 40))
    XCTAssertEqual(KeyboardGuard.headerValue(.front, holderName: "\u{0007}"), "guard=front")
  }

  func testTheNameIsCutTo40CharactersBeforeItIsEncodedAndTheGuardAlwaysGoes() {
    XCTAssertEqual(KeyboardGuard.headerLimit, 512)
    // 40 characters of a script with three bytes each: the whole name fits.
    let wide = KeyboardGuard.headerValue(.front, holderName: String(repeating: "\u{6F22}", count: 50)) ?? ""
    XCTAssertTrue(wide.hasPrefix("guard=front;holder=%E6%BC%A2"))
    XCTAssertLessThanOrEqual(wide.count, KeyboardGuard.headerLimit)
    let name = wide.components(separatedBy: "holder=").last?.removingPercentEncoding
    XCTAssertEqual(name, String(repeating: "\u{6F22}", count: 40))
    // Characters with many marks each: the name is cut further until the header fits, and the guard always goes.
    let marked = String(repeating: "e" + String(repeating: "\u{0301}", count: 20), count: 40)
    for state in [KeyboardGuard.front, .unknown, .leaked] {
      let value = KeyboardGuard.headerValue(state, holderName: marked) ?? ""
      XCTAssertTrue(value.hasPrefix("guard=" + state.rawValue), value)
      XCTAssertLessThanOrEqual(value.count, KeyboardGuard.headerLimit)
    }
  }

  func testTheNameKeepsItsCombiningMarks() {
    XCTAssertEqual(KeyboardGuard.appName("Cafe\u{0301} App"), "Cafe\u{0301} App")
    XCTAssertEqual(KeyboardGuard.headerValue(.front, holderName: "Cafe\u{0301}"), "guard=front;holder=Cafe%CC%81")
    // Only decimal digits: a raised two is no number of the name.
    XCTAssertEqual(KeyboardGuard.appName("App\u{00B2}"), "App")
  }

  func testTheTraceKeepsACleanBundleIdentifierOnly() {
    XCTAssertEqual(KeyboardGuard.bundleID("com.example.Browser"), "com.example.Browser")
    XCTAssertEqual(KeyboardGuard.bundleID("com.example.App-2_beta"), "com.example.App-2_beta")
    XCTAssertNil(KeyboardGuard.bundleID("Example Browser"))
    XCTAssertNil(KeyboardGuard.bundleID(nil))
    XCTAssertNil(KeyboardGuard.bundleID(""))
    XCTAssertNil(KeyboardGuard.bundleID(String(repeating: "a", count: 201)))
  }
}
