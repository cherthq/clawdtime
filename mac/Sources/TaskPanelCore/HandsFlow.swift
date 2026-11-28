import Foundation

/// Each sequence number is run once and answered once. A number that comes
/// again is never run again: the worker reads a missing answer as an unknown
/// outcome, and a second run would repeat an effect on the person's Mac.
public struct HandsLedger: Equatable, Sendable {
  /// The highest sequence number that the hands took. It is the `after` of the next read.
  public private(set) var last = 0
  private var instance: String?
  public init() {}
  /// True once for each number, in rising order.
  public mutating func claim(_ seq: Int) -> Bool {
    guard seq > last else { return false }
    last = seq
    return true
  }
  /// The task service that answers now. Another instance counts from the start again.
  public mutating func service(_ id: String) {
    if let instance, instance != id { last = 0 }
    instance = id
  }
}

/// Stop, as the hands keep it. After the person stops a run, a command that
/// waits is answered and not run. The next run starts free.
public struct HandsStop: Equatable, Sendable {
  public private(set) var stopped = false
  public init() {}
  public mutating func press() { stopped = true }
  /// What the service says about the run. Only the end of the run lifts Stop.
  public mutating func observe(active: Bool) { if !active { stopped = false } }
}

/// The last check before an event of the hands goes out. The guided cursor took
/// a moment to reach the place, and in that moment the person can have stopped
/// the work or taken the mouse. So the check comes after the glide, as late as
/// it can.
public enum HandsGate {
  /// Nil: the event may go. Otherwise nothing is sent, and this is what the worker hears.
  /// - `stopped`: Stop on the bar, or Escape held, at this Mac.
  /// - `watching` and `personActed`: the tap listens, and the person moved the mouse or pressed
  ///   a key since the command began, or, for input, during the run (`HandsOwnerWatch`). What the
  ///   worker checked may be another place now, so the worker pauses and asks.
  /// - `run`: what the service says now, read just before the event. Nil when it did not
  ///   answer. A stop that came through the chat, a call or the panel shows here as `stopping`.
  /// - `keyboardHidden`: the guard of the keyboard holds this input back (`KeyboardGuard.holdsBack`): an app guards
  ///   it (Secure Event Input), as it does for a password field. The tap then sees none of the person's keys, and so
  ///   no Escape held for Stop either. No key goes, whoever holds the guard. No other input goes while the keys go
  ///   to that app. Nothing is sent, and the worker asks. In a leak (`KeyboardGuard.leaked`) other input goes on.
  public static func refusal(stopped: Bool, watching: Bool, personActed: Bool, keyboardHidden: Bool = false, run: HandsNext.Run?) -> HandError? {
    check(stopped: stopped, watching: watching, personActed: personActed, keyboardHidden: keyboardHidden, run: run)?.error
  }
  /// The same rule as `refusal`, with the name of the check that refuses, for the trace of the hands.
  public static func check(stopped: Bool, watching: Bool, personActed: Bool, keyboardHidden: Bool = false,
                           run: HandsNext.Run?) -> (check: HandsCheck, error: HandError)? {
    if stopped { return (.stopped, .stoppedByPerson) }
    if watching && personActed { return (.personActed, .refused) }
    if keyboardHidden { return (.keyboardHidden, .refused) }
    // With no word from the service nothing is sent: its result could not be posted either.
    guard let run else { return (.serviceSilent, .failed) }
    if run.state == "stopping" { return (.serviceStopping, .stoppedByPerson) }
    // Only a request that runs may act. One that ended or waits for the person sends nothing.
    return run.active && run.state == "running" ? nil : (.runNotRunning, .refused)
  }
  /// The guard of the keyboard counts in a check of `command` (`keyboardHidden`). `begun`: the effect of a transition
  /// (`HandCommand.isTransition`) begins now (`transition`). A transition reads the guard at its start, and in the last
  /// check after the glide of the cursor. There a refusal is clean: nothing was done, and the worker names the app.
  /// During the effect, the app that comes forward moves the keyboard, and it can be the app that guards it. A refusal
  /// then would leave a result that is not known. Keys still never go while any app guards the keyboard: the shortcut
  /// of a desktop switch reads the guard again right before it goes (`HandsInput.keysGuarded`). Every other command
  /// reads the guard before each event.
  public static func guardCounts(_ command: HandCommand, begun: Bool) -> Bool { !(begun && command.isTransition) }
  /// The steps of a transition (`HandCommand.isTransition`), in their order. The guided cursor says the label (`say`).
  /// The last check (`check`) reads Stop, the person, the session, the guard of the keyboard and the service: a
  /// refusal there is clean. Only then does the guard leave the checks (`leaveGuard`, see `guardCounts`), right before
  /// the effect (`effect`): the app comes forward, the address opens, the app is told to quit, or the shortcut of the
  /// switch goes.
  @MainActor public static func transition<T>(say: () async -> Void, check: () async -> HandError?, leaveGuard: () -> Void,
                                              effect: () async -> Result<T, HandError>) async -> Result<T, HandError> {
    await say()
    if let refusal = await check() { return .failure(refusal) }
    leaveGuard()
    return await effect()
  }
  /// The result says that the person took the Mac: the worker then pauses and asks. Without the tap nobody
  /// listened, so nothing is said about the person.
  public static func interrupted(watching: Bool, personActed: Bool, keyboardHidden: Bool) -> Bool {
    watching && (personActed || keyboardHidden)
  }
}

/// What the person did with the mouse and the keys, as the hands keep it between commands. Times are seconds of
/// one clock, such as the system uptime.
///
/// When the person moves the mouse or presses a key during a run, the worker pauses and asks. So the person's input
/// during a run holds the next command that sends input, also between two commands and after a check look: the
/// screen may not be what the worker saw, and the person can still use the Mac. Two things forgive it. First, the
/// read of the run state that shows a new run (`started`), or a run that goes on after a pause that the person
/// answered in the chat of this Mac (`resumed`, `answeredHere`): the person's input up to that read was the request or
/// the answer, for example the yes for an action that the worker then sends with no look. An answer by a call or by
/// iMessage says nothing of the input at this Mac, so that read forgives nothing. Second, the first look of the whole
/// screen after that read: it forgives the input up to the time when it read the screen (`looked`). Its picture is
/// taken then, and the walk of the tree and the text recognition come after it. Input after the read and before that
/// look still holds an input, and input after that look read the screen counts. A pause that ended by itself with the
/// owner's trust (`resumedByTime`) had no answer, and the person may still use the Mac: its read forgives nothing, and
/// the first look forgives only the input before its start. Only the run state from the service tells a resume
/// (`HandsRunWatch`), never a time. A command that sends nothing (a look, a wait, a closer picture) says only what
/// happened during it.
///
/// Only input that a device of the Mac gave (the mouse, the trackpad, the keyboard) is the person's. The listening
/// tap also sees events with no mark that no device gave: macOS makes them, for example when a window of ClawdTime
/// moves, comes up or goes, or when an app comes to the front. So each event with no mark gets the time of the last
/// input of a device, as the HID system tells it when the tap sees the event. An event that macOS makes during a
/// long plan then has the time of the person's last real input and holds nothing when that input came before the
/// tap listened or before the first look. Real input has its own time, also when the tap reads it late.
///
/// Only the mark tells an event of the hands: any other event that the tap sees is the person's, also one that comes
/// a moment after a post of the hands. During typed text the hands post a key every few milliseconds, and the person's
/// click into another field then still counts and stops the text. An event that the hands post resets the idle time
/// of the HID system too, as input of a device does. So the time of the last key that the hands posted (`ownKey`)
/// matters only for the read of the keys while the tap is blind (`sawKeys`).
public struct HandsOwnerWatch: Equatable, Sendable {
  /// The mark on every event that the hands send.
  public static let handsMark: Int64 = 0x436C_6177_6454
  /// The tap and the HID system are read one after the other, and input gets to the tap a moment after the device
  /// gave it. Input this short a time before a start counts as after it: a doubt counts for the person.
  public static let slack = 0.1
  /// The person acted during this command, or, for a command that sends input, during the run (see the type).
  public private(set) var acted = false
  /// When the person last moved the mouse or pressed a key, at or after `from`.
  private var lastInput: Double?
  /// The person's input counts from this time, with the slack: from when the tap began to listen, and then from
  /// the start of the first look after the run started or went on.
  private var from: Double?
  /// The run started or went on after a pause for the person, and no look of the screen began since.
  private var starting = true
  /// The person started the run or answered its pause. False when the pause ended by itself (`resumedByTime`).
  private var answered = true
  /// When the hands first read that the run waits for the person, in this pause (`paused`).
  private var pausedAt: Double?
  /// When the person last sent words or a decision from the chat of this Mac (`answeredHere`).
  private var answerHere: Double?
  /// A move of the pointer up to this time does not count (`moveGrace`).
  private var movesIgnoredUntil: Double?
  /// The person's input at or before this time never counts: the read of a new run or of a resume (`resumed`). No
  /// slack: the person was asking or answering up to then.
  private var forgiven: Double?
  /// When this command began.
  private var commandBegan: Double?
  /// This command sends input.
  private var commandInput = false
  /// When the hands last posted an event of their own, for the trace, and the last key or modifier among them, for
  /// the read of the keys while the tap is blind.
  public private(set) var ownPost: Double?, ownKey: Double?
  /// macOS guarded the keyboard at a check or a poll since the HID system was last read with the guard off.
  private var blind = false
  /// Seconds after a key that the hands posted in which the last key of the HID system is that key.
  public static let ownKeyWindow = 0.5
  public init() {}
  /// The tap began to listen at `time`. It did not see the input before then.
  public mutating func listen(at time: Double) { from = max(from ?? time, time) }
  /// The tap saw an event at `time`. `mark` is the user data of its source. `hidIdle` is the time in seconds since
  /// a device of the Mac last gave input, read just before `time`. `kind`: what the event is (`InputKind`). An event
  /// of the hands counts for nothing, and a release never counts. Any other event is input of the person at
  /// `time - hidIdle`, whatever the hands posted just before it, except a move in `moveGrace` after the read of a
  /// resume that the person answered in the chat of this Mac. An idle time that cannot be read gives `time`. True when
  /// the event counted as the person's input for this command.
  /// What an event of the tap is for the person's input.
  public enum InputKind: Equatable, Sendable {
    /// A key or a button goes down, a modifier goes down, the wheel turns, or the pointer moves with a button down.
    case press
    /// The pointer moves with no button down.
    case move
    /// A key, a button or a modifier comes up. It follows a press and says nothing new: it never counts.
    case release
    /// `type`: the raw value of the `CGEventType`. `keyCode` and `flags`: the key and the modifier flags of the
    /// event, for a change of the modifiers. A type or a modifier that is not known is a press: a doubt counts for the
    /// person.
    public init(type: UInt32, keyCode: Int64, flags: UInt64) {
      switch type {
      case 2, 4, 11, 26: self = .release
      case 5: self = .move
      case 12:
        // The flag of the modifier is in the flags while the modifier is down. Caps Lock locks: it is a press.
        let flag: UInt64?
        switch keyCode {
        case 54, 55: flag = 0x100000 // Command
        case 56, 60: flag = 0x20000 // Shift
        case 58, 61: flag = 0x80000 // Option
        case 59, 62: flag = 0x40000 // Control
        case 63: flag = 0x800000 // Function
        default: flag = nil
        }
        self = flag.map { flags & $0 == 0 } == true ? .release : .press
      default: self = .press
      }
    }
  }
  /// Seconds after the read of a resume that the person answered in the chat of this Mac in which a move of the
  /// pointer with no button down does not count: the hand leaves the mouse after the answer.
  public static let moveGrace = 0.5
  @discardableResult public mutating func saw(at time: Double, mark: Int64, hidIdle: Double, kind: InputKind = .press) -> Bool {
    guard mark != Self.handsMark, kind != .release else { return false }
    let device = time - (hidIdle.isFinite && hidIdle > 0 ? hidIdle : 0)
    if kind == .move, let movesIgnoredUntil, device <= movesIgnoredUntil { return false }
    return saw(at: device)
  }
  /// A device gave input at `time`: the person moved the mouse or pressed a key. True when it counts for this command.
  @discardableResult public mutating func saw(at time: Double) -> Bool {
    if let forgiven, time <= forgiven { return false }
    if let from, time < from - Self.slack { return false }
    lastInput = max(lastInput ?? time, time)
    guard time >= (commandBegan ?? -.infinity) - Self.slack else { return false }
    acted = true
    return true
  }
  /// While macOS guards the keyboard the tap sees no key. The HID system tells, read at `time`, how many seconds
  /// ago a key last went down (`keyIdle`, see `KeyboardGuard.keyIdle`). That key is the person's input at
  /// `time - keyIdle`, with the rules and the slack of the tap, when it is not in `ownKeyWindow` after a key that the
  /// hands posted: a posted key resets that idle time too. A read can come later than the key: a key during the run
  /// and before a command that sends input still holds that input. True when it counts for this command.
  @discardableResult public mutating func sawKeys(at time: Double, keyIdle: Double?) -> Bool {
    guard let keyIdle, keyIdle.isFinite, keyIdle >= 0, time.isFinite else { return false }
    let key = time - keyIdle
    if let ownKey, key >= ownKey - Self.slack, key <= ownKey + Self.ownKeyWindow { return false }
    if let from, key < from - Self.slack { return false }
    if let forgiven, key <= forgiven { return false }
    if saw(at: key) { return true }
    guard commandInput else { return false }
    acted = true
    return true
  }
  /// A command begins at `time`. `input`: it sends input to the Mac, so the person's input of the run holds it.
  public mutating func begin(at time: Double, input: Bool) {
    commandBegan = time
    commandInput = input
    acted = input && lastInput != nil
  }
  /// The command that began at `began` gave a look of the whole screen, which began to read the screen at `captured`:
  /// its picture is taken then. Only the first look after the run started or went on forgives: the person's input up to
  /// `captured`. The look then says nothing of that input, and the worker does not pause for it. Input after
  /// `captured` counts. With no `captured`, the look read the screen at `began`.
  /// The hands read at `time` that the run waits for the person: a pause, a question, a yes for an action.
  public mutating func paused(at time: Double) { if pausedAt == nil, time.isFinite { pausedAt = time } }
  /// The person sent words or a decision from the chat of this Mac at `time`, for example the yes of a question.
  public mutating func answeredHere(at time: Double) {
    guard time.isFinite else { return }
    answerHere = max(answerHere ?? time, time)
  }
  public mutating func looked(began: Double, captured: Double? = nil) {
    guard starting, began.isFinite else { return }
    starting = false
    from = max(from ?? began, began)
    guard answered else {
      // Nobody answered: the look shows what the person did before it, and input during it still counts.
      if let lastInput, lastInput < began - Self.slack { self.lastInput = nil }
      return
    }
    forgive(upTo: max(began, captured.flatMap { $0.isFinite ? $0 : nil } ?? began))
  }
  /// The hands read at `time` that the run waited for the person and goes on now (`HandsRunWatch`). When the person
  /// answered in the chat of this Mac after the pause began (`answeredHere`), their input up to then was the answer:
  /// it no longer counts, and a move of the pointer in `moveGrace` after the read does not count either. An answer by
  /// a call or by iMessage forgives nothing here. Input after the read counts until the next look of the screen.
  public mutating func resumed(at time: Double) {
    starting = true; answered = true
    let here = pausedAt.map { (answerHere ?? -.infinity) >= $0 } ?? false
    pausedAt = nil; answerHere = nil
    guard here, time.isFinite else { return }
    forgive(upTo: time)
    movesIgnoredUntil = time + Self.moveGrace
  }
  /// The run goes on after a pause that ended by itself with the owner's trust: nobody answered, and the person may
  /// still use the Mac. The input up to now still counts. The next look forgives only the input before its start.
  public mutating func resumedByTime() { starting = true; answered = false; pausedAt = nil; answerHere = nil }
  /// The person's input up to `time` no longer counts.
  private mutating func forgive(upTo time: Double) {
    guard time.isFinite else { return }
    forgiven = max(forgiven ?? time, time)
    if let lastInput, lastInput <= time { self.lastInput = nil; acted = false }
  }
  /// The hands read a new run at `time` (`HandsRunWatch`). What the tap saw before says nothing about it, and the
  /// person's request up to then does not count. `listening`: the tap listens now, and so from `time`.
  public mutating func started(at time: Double, listening: Bool) {
    forget()
    if listening { listen(at: time) }
    forgive(upTo: time)
  }
  /// The hands posted an event of their own at `time`, just after it went. `key`: a key or a modifier.
  public mutating func posted(at time: Double, key: Bool) {
    guard time.isFinite else { return }
    ownPost = max(ownPost ?? time, time)
    if key { ownKey = max(ownKey ?? time, time) }
  }
  /// `secureInput`: macOS guards the keyboard at this check, so the tap sees no key. True when the HID system is read
  /// for the person's keys (`sawKeys`): the guard is on now, or it was on at an earlier check or poll (`poll`) and this
  /// is the first check since it turned off, so that keys typed while the tap was blind still count.
  public mutating func readsHiddenKeys(secureInput: Bool) -> Bool {
    if secureInput { blind = true; return true }
    defer { blind = false }
    return blind
  }
  /// The poll of Escape runs every `HandsGate.escapePoll` seconds while the tap listens, also between two commands,
  /// when no check runs. `secureInput`: macOS guards the keyboard at this poll. While it does, the poll reads the
  /// person's keys from the HID system (`keyIdle`, see `sawKeys`), and the first check after the guard drops reads them
  /// again (`readsHiddenKeys`). So keys typed while the tap is blind count, also when the guard is off again at the
  /// next check. True when a key counted for the command that runs, or that ran last.
  @discardableResult public mutating func poll(at time: Double, secureInput: Bool, keyIdle: () -> Double?) -> Bool {
    guard secureInput, readsHiddenKeys(secureInput: true) else { return false }
    return sawKeys(at: time, keyIdle: keyIdle())
  }
  /// The tap stopped listening, or a new run began: what the tap saw before says nothing about later. The posts of
  /// the hands still reset the idle time of the HID system, so they stay.
  public mutating func forget() {
    let posts = (ownPost, ownKey)
    self = HandsOwnerWatch()
    (ownPost, ownKey) = posts
  }
}

/// What the hands read of the run in each answer of the service, for the person's input (`HandsOwnerWatch`).
/// `started`: a new run, also when the panel did not read the end of the one before: its steps count from 0 again, or
/// its goal is another one. The run in a read has no number or time of its own, so a new run with the same goal that
/// the panel reads at the same step as the end of the one before reads as the same run.
/// `resumed`: the run waited for the person (`waiting_for_person`: a pause, a question, a yes for an action) and
/// runs again. `resumedByTime`: the same, but the pause ended by itself with the owner's trust, and nobody answered it
/// (`HandsPace.resumeHeader`). A pause that ends in Stop or in the end of the run is no resume.
public struct HandsRunWatch: Equatable, Sendable {
  public enum Change: Equatable, Sendable { case same, started, resumed, resumedByTime }
  /// The last run that was active, as read.
  private var last: HandsNext.Run?
  /// The run waited for the person since it last ran.
  private var waited = false
  public init() {}
  /// `resumedByTime`: the service said with this read that the run went on by itself after its last pause.
  public mutating func read(_ run: HandsNext.Run, resumedByTime: Bool = false) -> Change {
    guard run.active else { last = nil; waited = false; return .same }
    defer { last = run }
    let waits = run.state == "waiting_for_person"
    guard let last, run.step >= last.step, run.goal == last.goal else { waited = waits; return .started }
    if waits { waited = true; return .same }
    guard waited, run.state == "running" else { return .same }
    waited = false
    return resumedByTime ? .resumedByTime : .resumed
  }
}

/// Escape held for Stop while macOS guards the keyboard. The tap then sees no key, so the hands read the state of
/// the key in the HID system every `HandsGate.escapePoll` seconds. Escape down at each read for `HandsGate.escapeHold`
/// seconds is Stop, as a hold that the tap sees.
public struct EscapeHoldWatch: Equatable, Sendable {
  /// The first read of this hold that found Escape down.
  private var downSince: Double?
  /// This hold gave Stop already.
  private var stopped = false
  public init() {}
  /// One read at `time`: `down` says that Escape is down now. True once for each hold of `HandsGate.escapeHold`.
  public mutating func poll(at time: Double, down: Bool) -> Bool {
    guard down, time.isFinite else { downSince = nil; stopped = false; return false }
    let since = downSince ?? time
    downSince = since
    guard !stopped, time - since >= HandsGate.escapeHold else { return false }
    stopped = true
    return true
  }
  /// The tap reads Escape again: a hold starts from the beginning.
  public mutating func reset() { self = EscapeHoldWatch() }
}

extension HandsGate {
  /// The seconds that Escape is held for Stop, at the tap and in the HID system.
  public static let escapeHold = 0.6
  /// The seconds between two reads of Escape in the HID system while the tap is blind.
  public static let escapePoll = 0.1
}

/// How often the hands ask for the next command.
///
/// A service that holds a read (it answers with `HandsPace.heldHeader`) answers as soon as a command
/// waits, or when what runs changes, or after `hold`. The hands then read again at once: no command
/// waits for the next read. A service that answers at once is read at the old pace.
public enum HandsPace {
  /// Seconds between the starts of two reads while the worker runs, and while it does not, at a service
  /// that answers at once. The idle time is what a new request waits before the hands see it.
  public static let active = 0.12, idle = 0.25
  /// The longest time that one read waits at the service for a command. It is well under the time limit
  /// of one request of the panel (4 seconds), so a held read never counts as a service that is gone.
  public static let hold = 1.0
  /// The shortest time between the starts of two reads, also at a service that holds them: a service that
  /// says that it holds a read and still answers at once is never read more often than this.
  public static let shortestGap = 0.02
  /// The header with which a service says that it held the read.
  public static let heldHeader = "X-ClawdTime-Hands-Wait"
  /// The header with which a service says that a call shows the screen now: its value is `call`.
  public static let screenShownHeader = "X-ClawdTime-Screen-Shown"
  /// The header with which a service says that the run goes on by itself after a pause that nobody answered (the
  /// owner's trust): its value is `time` (`HandsRunWatch`).
  public static let resumeHeader = "X-ClawdTime-Hands-Resume", resumeByTime = "time"
  /// The header of each read with which the hands say what more they can read: `targets`, the elements of
  /// their last look one by one (`HandsReread`). A service that does not know it sends no such look.
  public static let readsHeader = "X-ClawdTime-Hands-Reads", readsValue = "targets"
  /// The wait before the next read. `elapsed` is how long the last read took, `held` says that the service
  /// held it, and `ran` that the hands just ran a command and posted its result. A service that does not
  /// answer is asked less often.
  public static func delay(active: Bool, failures: Int, elapsed: Double = 0, held: Bool = false, ran: Bool = false) -> Double {
    if failures > 0 { return min(5, pow(2, Double(min(failures, 4) - 1))) }
    let spent = elapsed.isFinite ? max(0, elapsed) : 0
    // The service waits for the next command itself.
    if held { return max(0, shortestGap - spent) }
    // The next command of a step usually comes a moment after a result: one read at once.
    if ran { return 0 }
    return max(0, (active ? Self.active : idle) - spent)
  }
  /// After this many reads with no answer, the bar goes: nothing can command the hands.
  public static let failuresBeforeQuiet = 3
}

/// What one command cost the hands, for the timing of a step: whole milliseconds and bytes, nothing of
/// the screen. Nil is a part that the command did not have. The panel sends it with the result, in a
/// header that a service which does not know it leaves alone.
public struct HandsCost: Equatable, Sendable {
  /// Taking the picture, and writing it as a JPEG with its base64.
  public var captureMs: Int?, encodeMs: Int?
  /// The bytes of the JPEG.
  public var imageBytes: Int?
  /// The walk of the Accessibility tree.
  public var walkMs: Int?
  /// The Vision OCR fallback when the Accessibility tree is sparse.
  public var ocrMs: Int?
  /// The guided cursor on its way and its wait at the target, before an input.
  public var glideMs: Int?
  public init(captureMs: Int? = nil, encodeMs: Int? = nil, imageBytes: Int? = nil, walkMs: Int? = nil, glideMs: Int? = nil, ocrMs: Int? = nil) {
    self.captureMs = captureMs; self.encodeMs = encodeMs; self.imageBytes = imageBytes; self.walkMs = walkMs; self.glideMs = glideMs; self.ocrMs = ocrMs
  }
  /// The name of the header.
  public static let header = "X-ClawdTime-Hands-Cost"
  /// Whole milliseconds of `seconds`, never below zero and never more than a day.
  public static func milliseconds(_ seconds: Double) -> Int {
    guard seconds.isFinite else { return 0 }
    return Int(min(86_400_000, max(0, (seconds * 1000).rounded())))
  }
  /// Adds the parts of another look or glide of the same command.
  public mutating func add(_ other: HandsCost) {
    func bounded(_ value: Int?) -> Int { max(0, min(86_400_000, value ?? 0)) }
    func sum(_ a: Int?, _ b: Int?) -> Int? { a == nil && b == nil ? nil : min(86_400_000, bounded(a) + bounded(b)) }
    captureMs = sum(captureMs, other.captureMs); encodeMs = sum(encodeMs, other.encodeMs)
    imageBytes = sum(imageBytes, other.imageBytes); walkMs = sum(walkMs, other.walkMs)
    ocrMs = sum(ocrMs, other.ocrMs); glideMs = sum(glideMs, other.glideMs)
  }
  /// The value of the header, for example `capture=93;encode=21;bytes=183422;walk=412`. Nil when the
  /// command had none of the parts.
  public var headerValue: String? {
    let parts: [(String, Int?)] = [("capture", captureMs), ("encode", encodeMs), ("bytes", imageBytes), ("walk", walkMs), ("ocr", ocrMs), ("glide", glideMs)]
    let shown = parts.compactMap { name, value in value.map { "\(name)=\(max(0, min(86_400_000, $0)))" } }
    return shown.isEmpty ? nil : shown.joined(separator: ";")
  }
}
