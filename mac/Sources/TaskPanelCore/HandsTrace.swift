import Foundation

/// A check of the hands that can hold back a command. The trace names it when it refuses.
public enum HandsCheck: String, CaseIterable, Sendable {
  /// Stop on the bar or Escape held, at this Mac.
  case stopped
  /// The screen is locked, or the session of another person is in front.
  case sessionClosed = "session_closed"
  /// The listening tap does not listen.
  case notWatching = "not_watching"
  /// The person moved the mouse or pressed a key (`HandsOwnerWatch`).
  case personActed = "person_acted"
  /// macOS guards the keyboard (Secure Event Input).
  case keyboardHidden = "keyboard_hidden"
  /// The field that has the keyboard is a password field.
  case secureFocus = "secure_focus"
  /// A window of ClawdTime has the keyboard.
  case keyboardOwn = "keyboard_own"
  /// A window of ClawdTime takes clicks at the place.
  case ownWindow = "own_window"
  case noAccessibility = "no_accessibility"
  case noScreenRecording = "no_screen_recording"
  /// The task service did not answer the check.
  case serviceSilent = "service_silent"
  /// The task service stops the run.
  case serviceStopping = "service_stopping"
  /// The run at the task service does not run now.
  case runNotRunning = "run_not_running"
  /// The windows in front are not as the look saw them.
  case staleObservation = "stale_observation"
  /// A small window of the app in front covers the place.
  case targetHidden = "target_hidden"
  /// A place is not on the main display.
  case offScreen = "off_screen"
  /// The key is not a key that the hands may press.
  case keyNotPermitted = "key_not_permitted"
  /// The name of the app or the address is not one that the hands take.
  case badTarget = "bad_target"
  /// The input stopped part of the way, for a reason that an earlier line names.
  case inputCut = "input_cut"
}

/// The opt-in diagnostic trace of the hands. It is off unless `CLAWDTIME_HANDS_TRACE` names an absolute path. Then
/// the panel appends one JSON line for each decision to that file, which only its owner can read: each refusal with
/// the check that refused, each event of the tap that does not carry the mark of the hands, and each time that macOS
/// switches the tap off. A line holds numbers, true or false, and names from this code only. It never holds a key
/// code, a character, a place on the screen, a window title or the name of an app. A refusal for a guarded keyboard
/// holds the bundle identifier of the app that guards it, and nothing more of that app.
public final class HandsTrace: @unchecked Sendable {
  /// The variable that names the file.
  public static let setting = "CLAWDTIME_HANDS_TRACE"
  /// The file that the variable names. Nil when it is not set or does not name an absolute path.
  public static func path(environment: [String: String]) -> String? {
    guard let value = environment[setting], value.hasPrefix("/"), !value.contains("\0") else { return nil }
    return value
  }
  /// The trace of this process. Nil, and so no cost, when the variable is not set.
  public static let shared: HandsTrace? = HandsTrace(environment: ProcessInfo.processInfo.environment)

  private let descriptor: Int32
  private let lock = NSLock()

  /// Opens the file that the variable names for appending, owner only. A link is never followed. Nil with no trace.
  public init?(environment: [String: String]) {
    guard let path = Self.path(environment: environment) else { return nil }
    let made = open(path, O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
    guard made >= 0 else { return nil }
    var info = stat()
    // Only a plain file of this user. A file that was there with wider rights becomes owner only.
    guard fstat(made, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_uid == getuid(), fchmod(made, 0o600) == 0 else {
      close(made)
      return nil
    }
    descriptor = made
  }
  deinit { close(descriptor) }

  /// A check refused a command. `site` is the place in the code. `command` is the kind of the command. `keyboard`:
  /// the state of Secure Event Input (`front`, `own`, `unknown` or `leaked`) when the check reads it, with `holder`,
  /// the bundle identifier of the app that guards the keyboard (`KeyboardGuard.bundleID`). Nil: the check does not read it.
  public func refusal(_ check: HandsCheck, site: StaticString, command: String?, seq: Int?, at time: Double,
                      keyboard: KeyboardGuard? = nil, holder: String? = nil) {
    var fields = [("t", number(time)), ("kind", text("refusal")), ("check", text(check.rawValue)), ("site", text(Self.name(site.description))),
                  ("command", command.map { text(Self.name($0)) } ?? "null"), ("seq", seq.map(String.init) ?? "null")]
    if let keyboard {
      fields += [("guard", text(keyboard.rawValue)), ("holder", KeyboardGuard.bundleID(holder).map(text) ?? "null")]
    }
    write(fields)
  }
  /// The tap saw an event with no mark of the hands. `type` is its event type number, `pid` the process of its
  /// source, `sourceState` the state id of its source. `hidIdle` and `sessionIdle` are the seconds since the last
  /// input of the HID system and of the combined session. `person`: the event counted as the person's for this
  /// command. `acted`: the person counts as one who acted, after this event. `sinceOwn`: seconds since the hands last
  /// posted an event of their own.
  public func event(type: Int, pid: Int64, sourceState: Int64, hidIdle: Double, sessionIdle: Double, person: Bool, acted: Bool,
                    sinceOwn: Double?, at time: Double) {
    write([("t", number(time)), ("kind", text("event")), ("type", String(type)), ("pid", String(pid)), ("state", String(sourceState)),
           ("hid_idle", number(hidIdle)), ("session_idle", number(sessionIdle)), ("person", String(person)), ("acted", String(acted)),
           ("since_own", sinceOwn.map(number) ?? "null")])
  }
  /// macOS switched the tap off: it took too long (`timeout`) or the person's input did it.
  public func tapDisabled(timeout: Bool, at time: Double) {
    write([("t", number(time)), ("kind", text("tap_disabled")), ("reason", text(timeout ? "timeout" : "user_input"))])
  }
  /// The tap began or stopped to listen.
  public func tap(listening: Bool, at time: Double) {
    write([("t", number(time)), ("kind", text(listening ? "tap_on" : "tap_off"))])
  }
  /// What the service says about the run changed for the person's input (`HandsRunWatch`): `started` or `resumed`.
  public func run(_ change: StaticString, at time: Double) {
    write([("t", number(time)), ("kind", text("run")), ("change", text(Self.name(change.description)))])
  }
  /// What a command gave the worker.
  public func result(command: String, seq: Int, error: HandError?, interrupted: Bool, submitted: Bool, at time: Double) {
    write([("t", number(time)), ("kind", text("result")), ("command", text(Self.name(command))), ("seq", String(seq)),
           ("error", error.map { text($0.rawValue) } ?? "null"), ("interrupted", String(interrupted)), ("submitted", String(submitted))])
  }

  /// Only the letters and the underscores of a name from the contract: nothing else can reach the file.
  private static func name(_ value: String) -> String {
    String(value.unicodeScalars.filter { ("a"..."z").contains($0) || $0 == "_" }.prefix(40).map(Character.init))
  }
  private func text(_ value: String) -> String { "\"" + value + "\"" }
  private func number(_ value: Double) -> String { value.isFinite ? String(format: "%.4f", value) : "null" }
  private func write(_ fields: [(String, String)]) {
    let line = "{" + fields.map { "\"\($0.0)\":\($0.1)" }.joined(separator: ",") + "}\n"
    let bytes = Array(line.utf8)
    lock.lock(); defer { lock.unlock() }
    // One write for each line: with O_APPEND the lines of the panel never mix.
    _ = bytes.withUnsafeBufferPointer { Darwin.write(descriptor, $0.baseAddress, $0.count) }
  }
}
