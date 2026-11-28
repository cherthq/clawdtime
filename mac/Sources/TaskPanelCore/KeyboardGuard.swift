import Foundation

/// Secure Event Input, and what it means for the hands. While any app guards the keyboard, the listening tap of the
/// hands sees none of the person's keys, Escape held for Stop among them. Keys of the hands (typed text, a key, a
/// shortcut, a paste) never go then, whoever guards it: a field that the hands cannot tell can still get them
/// (`holdsBack(keys:)`). For other input, where the keys go decides:
///
/// - `front`, `own`, `unknown`: the keys go to the app that guards them. That is the app in front, the app of the
///   focused element (a panel that does not come to the front, or a password prompt of the system), the focused app,
///   a helper of one of them, ClawdTime itself, or an app that cannot be told. The keyboard is guarded: no input
///   goes, and the worker asks.
/// - `leaked`: an app away from the front and the focus keeps the guard on, for example after its password field
///   closed. The keys go to the focused element, not to the holder. The tap still sees the mouse, and the HID system
///   still tells when a key went down (`HandsOwnerWatch.sawKeys`), so other input goes on.
/// - `off`: nothing guards the keyboard.
public enum KeyboardGuard: String, CaseIterable, Sendable {
  case off
  case front
  case own
  case unknown
  case leaked

  /// The keys go to the app that guards them: no input of the hands goes.
  public var guarded: Bool { self == .front || self == .own || self == .unknown }
  /// The hands hold back input of this kind now. `keys`: typed text, a key, a shortcut or a paste
  /// (`HandCommand.sendsKeys`). Keys wait for any guard. Other input waits for a guarded keyboard only.
  public func holdsBack(keys: Bool) -> Bool { keys ? self != .off : guarded }

  /// An app as the decision needs it: its process and its bundle identifier.
  public struct App: Equatable, Sendable {
    public let pid: Int32
    public let bundleID: String?
    public init(pid: Int32, bundleID: String?) { self.pid = pid; self.bundleID = bundleID }
  }

  /// What the read of the focused element, system wide, gave.
  public enum Focus: Equatable, Sendable {
    /// The element that has the keyboard is in this app.
    case app(App)
    /// macOS answered that no element has the keyboard: no value (`kAXErrorNoValue`), or no such attribute
    /// (`kAXErrorAttributeUnsupported`). Many apps, such as a terminal or a game, show none.
    case noElement
    /// The read did not tell: a timeout, an app that did not answer, another error, or an element with no process.
    case unknown
    /// The values of `kAXErrorNoValue` and `kAXErrorAttributeUnsupported`.
    public static let noValue: Int32 = -25212, attributeUnsupported: Int32 = -25205
    /// The answer of the read: `axError` is the raw value of its `AXError` (0 is success), and `app` the app of the
    /// element that it gave, nil when it gave none or its process cannot be told.
    public init(axError: Int32, app: App?) {
      if axError == 0, let app, app.pid > 0 { self = .app(app) }
      else if axError == Self.noValue || axError == Self.attributeUnsupported { self = .noElement }
      else { self = .unknown }
    }
  }

  /// `secureInput`: macOS guards the keyboard now. `holder`: the app that guards it, nil when it cannot be told.
  /// `front`: the app in front. `focused`: what the read of the element that has the keyboard, system wide, gave.
  /// `focusedApp`: the app that has the keyboard focus, system wide, also a panel that does not come to the front,
  /// nil when it cannot be told. Many apps, such as a terminal or a game, show no focused element: when macOS answers
  /// so (`Focus.noElement`), the focused app tells where the keys go. A read of the element that did not tell
  /// (`Focus.unknown`, for example a timeout) leaves it unknown. `ownPID`: the process of ClawdTime. A doubt counts as a
  /// guarded keyboard. A leak needs a known holder that is not ClawdTime and not the app in front, and at least one
  /// known focus (the element, or the focused app). The holder is not the app of a known focus.
  public static func state(secureInput: Bool, holder: App?, front: App?, focused: Focus, focusedApp: App? = nil,
                           ownPID: Int32) -> KeyboardGuard {
    guard secureInput else { return .off }
    guard let holder, holder.pid > 0 else { return .unknown }
    if holder.pid == ownPID { return .own }
    guard let front, front.pid > 0 else { return .unknown }
    if holds(holder, front) { return .front }
    var focus: [App] = []
    switch focused {
    case .app(let app) where app.pid > 0: focus.append(app)
    case .noElement: break
    default: return .unknown
    }
    if let focusedApp, focusedApp.pid > 0 { focus.append(focusedApp) }
    guard !focus.isEmpty else { return .unknown }
    if focus.contains(where: { holds(holder, $0) }) { return .front }
    return .leaked
  }
  /// `holder` is `app`: the same process, or a helper of it by the bundle identifier.
  private static func holds(_ holder: App, _ app: App) -> Bool {
    holder.pid == app.pid || isHelper(holder.bundleID, of: app.bundleID)
  }
  /// `helper` is the app `app` itself or one of its helpers, by the bundle identifier.
  private static func isHelper(_ helper: String?, of app: String?) -> Bool {
    guard let helper, let app, !helper.isEmpty, !app.isEmpty else { return false }
    return helper == app || helper.hasPrefix(app + ".")
  }

  /// The process that guards the keyboard in this session, from the `IOConsoleUsers` array of the IORegistry root.
  /// The entry of this session has `sessionID`. With no session number, or entries with none, it is the entry of
  /// `userID` on the console. Nil when it cannot be told: no such entry, more than one, or no process in it.
  public static func holderPID(consoleUsers: [[String: Any]], sessionID: Int?, userID: Int?) -> Int32? {
    let entries: [[String: Any]]
    if let sessionID, consoleUsers.contains(where: { $0["kCGSSessionIDKey"] is Int }) {
      entries = consoleUsers.filter { ($0["kCGSSessionIDKey"] as? Int) == sessionID }
    } else if let userID {
      entries = consoleUsers.filter { ($0["kCGSSessionUserIDKey"] as? Int) == userID && ($0["kCGSSessionOnConsoleKey"] as? Bool) == true }
    } else { return nil }
    guard entries.count == 1, let pid = entries[0]["kCGSSessionSecureInputPID"] as? Int, pid > 0, pid <= Int(Int32.max) else { return nil }
    return Int32(pid)
  }

  /// The seconds since a key of the keyboard last went down or a modifier changed, as the HID system tells them.
  /// Nil when neither is a number.
  public static func keyIdle(keyDown: Double, flagsChanged: Double) -> Double? {
    let known = [keyDown, flagsChanged].filter { $0.isFinite && $0 >= 0 }
    return known.min()
  }

  /// The field that has the keyboard counts as a password field. `tree`: what the Accessibility tree says, nil
  /// when it does not say. Any guard counts, a leak too: the tree can be wrong about where the keys go.
  public static func focusIsSecure(tree: Bool?, keyboard: KeyboardGuard) -> Bool {
    tree == true || keyboard != .off
  }

  /// The header of a result that the hands held back for a guarded keyboard. A service that does not know it leaves
  /// it alone, and reads the result as before.
  public static let header = "X-ClawdTime-Hands-Keyboard"
  /// The longest value of the header. The service reads no name from a longer one, and keeps the guard.
  public static let headerLimit = 512
  /// For example `guard=front;holder=Example%20Browser`. The name is cut to 40 characters (`appName`) before it is
  /// percent-encoded as UTF-8, and cut further while the value is longer than `headerLimit`. The guard always goes,
  /// also when no name fits. ClawdTime goes with no name. In a leak only keys wait, and the header names the app that
  /// keeps the guard. Nil when nothing guards the keyboard.
  public static func headerValue(_ state: KeyboardGuard, holderName: String?) -> String? {
    guard state != .off else { return nil }
    let value = "guard=" + state.rawValue
    guard state != .own, var name = appName(holderName) else { return value }
    while !name.isEmpty {
      if let encoded = name.addingPercentEncoding(withAllowedCharacters: headerSafe),
        value.count + ";holder=".count + encoded.count <= headerLimit {
        return value + ";holder=" + encoded
      }
      name = String(name.dropLast()).trimmingCharacters(in: .whitespaces)
    }
    return value
  }
  private static let headerSafe = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789")

  /// What the bar says while the hands wait for a guarded keyboard: which app guards it, and what the person does.
  public static func detail(_ state: KeyboardGuard, holderName: String?) -> String {
    guard let name = state == .own ? "ClawdTime" : appName(holderName) else {
      return "macOS guards the keyboard for a password field. Click outside that field, then ask me again."
    }
    return "\(name) guards the keyboard for a password field. Click outside that field in \(name), then ask me again."
  }

  /// The name of an app as the bar and the worker say it: one line of letters with their combining marks, decimal
  /// digits and a few signs, at most 40 characters as a person reads them. Nil when nothing is left. The service reads
  /// the name with the same rule (`parseKeyboardGuard`).
  public static func appName(_ raw: String?) -> String? {
    guard let raw else { return nil }
    let kept = raw.unicodeScalars.prefix(400).map { scalar -> Character in
      if CharacterSet.letters.contains(scalar) || CharacterSet.decimalDigits.contains(scalar) || " .-&'()+".unicodeScalars.contains(scalar) {
        return Character(scalar)
      }
      return " "
    }
    let line = String(kept).split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
    let short = String(line.prefix(40)).trimmingCharacters(in: .whitespaces)
    return short.isEmpty ? nil : short
  }

  /// A bundle identifier for the trace of the hands: ASCII letters, numbers, dots, hyphens and underscores only,
  /// at most 200 characters. Nil for anything else, such as the name of an app.
  public static func bundleID(_ raw: String?) -> String? {
    guard let raw, !raw.isEmpty, raw.count <= 200,
      raw.unicodeScalars.allSatisfy({ $0.isASCII && (CharacterSet.alphanumerics.contains($0) || "._-".unicodeScalars.contains($0)) }) else { return nil }
    return raw
  }
}
