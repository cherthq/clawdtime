import XCTest
@testable import TaskPanelCore

/// The trace of the hands is a diagnosis aid. It is off unless `CLAWDTIME_HANDS_TRACE` names an absolute path. It
/// names the check that refused, and it holds no key code, no character, no place and no window title.
final class HandsTraceTests: XCTestCase {
  private var folder: URL!

  override func setUpWithError() throws {
    folder = FileManager.default.temporaryDirectory.appendingPathComponent("hands-trace-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  }
  override func tearDownWithError() throws { try? FileManager.default.removeItem(at: folder) }

  private func lines(_ url: URL) throws -> [[String: Any]] {
    let text = try String(contentsOf: url, encoding: .utf8)
    return try text.split(separator: "\n").map {
      try XCTUnwrap(JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any])
    }
  }

  func testNoTraceWithoutAnAbsolutePath() throws {
    XCTAssertNil(HandsTrace.path(environment: [:]))
    XCTAssertNil(HandsTrace(environment: [:]))
    XCTAssertNil(HandsTrace(environment: [HandsTrace.setting: ""]))
    XCTAssertNil(HandsTrace(environment: [HandsTrace.setting: "on"]))
    XCTAssertNil(HandsTrace(environment: [HandsTrace.setting: "trace.jsonl"]))
    XCTAssertFalse(FileManager.default.fileExists(atPath: "trace.jsonl"))
    XCTAssertFalse(FileManager.default.fileExists(atPath: "on"))
    XCTAssertEqual(HandsTrace.setting, "CLAWDTIME_HANDS_TRACE")
  }

  func testTheFileIsOwnerOnlyAndAppended() throws {
    let url = folder.appendingPathComponent("hands.jsonl")
    // A file that was there with wider rights becomes owner only.
    FileManager.default.createFile(atPath: url.path, contents: Data(), attributes: [.posixPermissions: 0o644])
    let trace = try XCTUnwrap(HandsTrace(environment: [HandsTrace.setting: url.path]))
    trace.tapDisabled(timeout: true, at: 1)
    trace.tapDisabled(timeout: false, at: 2)
    let mode = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)
    XCTAssertEqual(mode.intValue & 0o777, 0o600)
    let written = try lines(url)
    XCTAssertEqual(written.map { $0["kind"] as? String }, ["tap_disabled", "tap_disabled"])
    XCTAssertEqual(written.map { $0["reason"] as? String }, ["timeout", "user_input"])
  }

  func testALinkIsNeverFollowed() throws {
    let target = folder.appendingPathComponent("elsewhere.jsonl")
    FileManager.default.createFile(atPath: target.path, contents: Data())
    let link = folder.appendingPathComponent("link.jsonl")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
    XCTAssertNil(HandsTrace(environment: [HandsTrace.setting: link.path]))
  }

  func testARefusalNamesTheCheckAndTheCommand() throws {
    let url = folder.appendingPathComponent("refusal.jsonl")
    let trace = try XCTUnwrap(HandsTrace(environment: [HandsTrace.setting: url.path]))
    trace.refusal(.personActed, site: "last_check", command: HandCommand.openApp(name: "Calculator").kind, seq: 3, at: 10.5)
    trace.refusal(.sessionClosed, site: "act", command: "open_app", seq: 3, at: 10.6)
    trace.result(command: "open_app", seq: 3, error: .refused, interrupted: true, submitted: false, at: 10.7)
    let written = try lines(url)
    XCTAssertEqual(written.count, 3)
    XCTAssertEqual(written[0]["kind"] as? String, "refusal")
    XCTAssertEqual(written[0]["check"] as? String, "person_acted")
    XCTAssertEqual(written[0]["site"] as? String, "last_check")
    XCTAssertEqual(written[0]["command"] as? String, "open_app")
    XCTAssertEqual(written[0]["seq"] as? Int, 3)
    XCTAssertEqual(written[1]["check"] as? String, "session_closed")
    XCTAssertEqual(written[2]["kind"] as? String, "result")
    XCTAssertEqual(written[2]["error"] as? String, "refused")
    XCTAssertEqual(written[2]["interrupted"] as? Bool, true)
    // The app's name is in the command, and the trace never writes it.
    XCTAssertFalse(try String(contentsOf: url, encoding: .utf8).contains("Calculator"))
  }

  func testARunLineSaysThatARunStartedOrWentOnAfterThePerson() throws {
    let url = folder.appendingPathComponent("run.jsonl")
    let trace = try XCTUnwrap(HandsTrace(environment: [HandsTrace.setting: url.path]))
    trace.run("started", at: 1)
    trace.run("resumed", at: 2)
    let written = try lines(url)
    XCTAssertEqual(written.map { $0["kind"] as? String }, ["run", "run"])
    XCTAssertEqual(written.map { $0["change"] as? String }, ["started", "resumed"])
    XCTAssertEqual(written.map { Set($0.keys) }, [["t", "kind", "change"], ["t", "kind", "change"]])
  }

  func testAKeyboardRefusalSaysWhetherTheGuardWasLeakedOrInFrontAndTheBundleIdentifierOnly() throws {
    let url = folder.appendingPathComponent("guard.jsonl")
    let trace = try XCTUnwrap(HandsTrace(environment: [HandsTrace.setting: url.path]))
    trace.refusal(.keyboardHidden, site: "before_command", command: "open_app", seq: 4, at: 11, keyboard: .front, holder: "com.example.Browser")
    trace.refusal(.secureFocus, site: "may_type", command: "type", seq: 5, at: 12, keyboard: .leaked, holder: "com.example.Browser")
    trace.refusal(.keyboardHidden, site: "last_check", command: "click", seq: 6, at: 13, keyboard: .unknown, holder: nil)
    // A name of an app is not a bundle identifier, and does not go.
    trace.refusal(.keyboardHidden, site: "last_check", command: "click", seq: 7, at: 14, keyboard: .front, holder: "Example Browser")
    trace.refusal(.personActed, site: "last_check", command: "click", seq: 8, at: 15)
    let written = try lines(url)
    XCTAssertEqual(written.count, 5)
    XCTAssertEqual(written[0]["check"] as? String, "keyboard_hidden")
    XCTAssertEqual(written[0]["guard"] as? String, "front")
    XCTAssertEqual(written[0]["holder"] as? String, "com.example.Browser")
    XCTAssertEqual(written[1]["guard"] as? String, "leaked")
    XCTAssertEqual(written[1]["holder"] as? String, "com.example.Browser")
    XCTAssertEqual(written[2]["guard"] as? String, "unknown")
    XCTAssertTrue(written[2]["holder"] is NSNull)
    XCTAssertTrue(written[3]["holder"] is NSNull)
    // Other refusals keep their old shape.
    XCTAssertNil(written[4]["guard"])
    XCTAssertNil(written[4]["holder"])
    XCTAssertFalse(try String(contentsOf: url, encoding: .utf8).contains("Example Browser"))
  }

  func testAnEventLineHoldsNoKeyCodeNoCharacterAndNoPlace() throws {
    let url = folder.appendingPathComponent("event.jsonl")
    let trace = try XCTUnwrap(HandsTrace(environment: [HandsTrace.setting: url.path]))
    trace.event(type: 10, pid: 412, sourceState: 1, hidIdle: 0.0123, sessionIdle: 0.0101, person: true, acted: true,
                sinceOwn: 0.015, at: 20)
    trace.event(type: 5, pid: 0, sourceState: 0, hidIdle: .infinity, sessionIdle: .nan, person: false, acted: false,
                sinceOwn: nil, at: 21)
    let written = try lines(url)
    XCTAssertEqual(written.count, 2)
    let allowed: Set<String> = ["t", "kind", "type", "pid", "state", "hid_idle", "session_idle", "person", "acted", "since_own"]
    for line in written { XCTAssertEqual(Set(line.keys), allowed) }
    XCTAssertEqual(written[0]["type"] as? Int, 10)
    XCTAssertEqual(written[0]["pid"] as? Int, 412)
    XCTAssertEqual(written[0]["state"] as? Int, 1)
    XCTAssertEqual(try XCTUnwrap(written[0]["hid_idle"] as? Double), 0.0123, accuracy: 0.0001)
    XCTAssertEqual(try XCTUnwrap(written[0]["since_own"] as? Double), 0.015, accuracy: 0.0001)
    XCTAssertEqual(written[0]["person"] as? Bool, true)
    // A value that is not a number is written as null, so every line stays JSON.
    XCTAssertTrue(written[1]["hid_idle"] is NSNull)
    XCTAssertTrue(written[1]["session_idle"] is NSNull)
    XCTAssertTrue(written[1]["since_own"] is NSNull)
    let text = try String(contentsOf: url, encoding: .utf8)
    for word in ["key", "code", "char", "title", "x\"", "y\""] { XCTAssertFalse(text.contains(word), word) }
  }

  func testTheGateNamesTheCheckThatRefuses() {
    let running = HandsNext.Run(active: true, goal: "", step: 0, state: "running")
    func check(stopped: Bool = false, watching: Bool = true, acted: Bool = false, hidden: Bool = false, run: HandsNext.Run?) -> HandsCheck? {
      HandsGate.check(stopped: stopped, watching: watching, personActed: acted, keyboardHidden: hidden, run: run)?.check
    }
    XCTAssertNil(check(run: running))
    XCTAssertEqual(check(stopped: true, run: running), .stopped)
    XCTAssertEqual(check(acted: true, run: running), .personActed)
    XCTAssertEqual(check(hidden: true, run: running), .keyboardHidden)
    XCTAssertEqual(check(run: nil), .serviceSilent)
    XCTAssertEqual(check(run: .init(active: true, goal: "", step: 0, state: "stopping")), .serviceStopping)
    XCTAssertEqual(check(run: .init(active: false, goal: "", step: 0, state: "done")), .runNotRunning)
    XCTAssertEqual(HandsCheck.personActed.rawValue, "person_acted")
    XCTAssertEqual(HandsCheck.keyboardHidden.rawValue, "keyboard_hidden")
    XCTAssertEqual(HandsCheck.sessionClosed.rawValue, "session_closed")
    XCTAssertEqual(HandsCheck.notWatching.rawValue, "not_watching")
    XCTAssertEqual(HandsCheck.secureFocus.rawValue, "secure_focus")
    // The named check gives the same answer as the gate always gave.
    let runs: [HandsNext.Run?] = [running, nil, .init(active: true, goal: "", step: 0, state: "stopping"),
                                  .init(active: true, goal: "", step: 0, state: "waiting_for_person")]
    for stopped in [false, true] { for watching in [false, true] { for acted in [false, true] { for hidden in [false, true] {
      for run in runs {
        XCTAssertEqual(HandsGate.check(stopped: stopped, watching: watching, personActed: acted, keyboardHidden: hidden, run: run)?.error,
                       HandsGate.refusal(stopped: stopped, watching: watching, personActed: acted, keyboardHidden: hidden, run: run))
      }
    } } } }
  }

  func testTheWatchSaysWhetherAnEventCountedAsThePerson() {
    var watch = HandsOwnerWatch()
    watch.listen(at: 0)
    watch.begin(at: 100, input: true)
    // An event of the hands never counts.
    XCTAssertFalse(watch.saw(at: 101, mark: HandsOwnerWatch.handsMark, hidIdle: 0))
    // An event with no mark, while no device gave input for a long time, does not count.
    XCTAssertFalse(watch.saw(at: 101, mark: 0, hidIdle: 80))
    XCTAssertFalse(watch.acted)
    // An event with no mark right after a device gave input counts.
    XCTAssertTrue(watch.saw(at: 101, mark: 0, hidIdle: 0.01))
    XCTAssertTrue(watch.acted)
  }
}
