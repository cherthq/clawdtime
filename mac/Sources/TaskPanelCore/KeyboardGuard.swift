import Foundation

/// Secure Event Input, and what it means for the hands. While any app guards the keyboard, the listening tap of the
/// hands sees none of the person's keys, Escape held for Stop among them. Where the keys go decides what that means:
///
/// - `front`, `own`, `unknown`: the keys go to the app that guards them. That is the app in front (or a helper of it),
///   ClawdTime itself, or an app that cannot be told. The keyboard is guarded: no input goes, and the worker asks.
/// - `leaked`: an app in the background keeps the guard on, for example after its password field closed. The keys go
///   to the app in front, not to the holder. The tap still sees the mouse, and the HID system still tells when a key
///   went down (`HandsOwnerWatch.sawKeys`), so the hands go on.
/// - `off`: nothing guards the keyboard.
public enum KeyboardGuard: String, CaseIterable, Sendable {
  case off
  case front
  case own
  case unknown
  case leaked

  /// The keys go to the app that guards them: no input of the hands goes.
  public var guarded: Bool { self == .front || self == .own || self == .unknown }

  /// An app as the decision needs it: its process and its bundle identifier.
  public struct App: Equatable, Sendable {
    public let pid: Int32
    public let bundleID: String?
    public init(pid: Int32, bundleID: String?) { self.pid = pid; self.bundleID = bundleID }
  }

  /// `secureInput`: macOS guards the keyboard now. `holder`: the app that guards it, nil when it cannot be told.
  /// `front`: the app in front, nil when it cannot be told. `ownPID`: the process of ClawdTime. A doubt counts as a
  /// guarded keyboard.
  public static func state(secureInput: Bool, holder: App?, front: App?, ownPID: Int32) -> KeyboardGuard {
    guard secureInput else { return .off }
    guard let holder, holder.pid > 0 else { return .unknown }
    if holder.pid == ownPID { return .own }
    guard let front, front.pid > 0 else { return .unknown }
    if holder.pid == front.pid || isHelper(holder.bundleID, of: front.bundleID) { return .front }
    return .leaked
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
  /// when it does not say. A guarded keyboard always counts. A leak alone does not, unless the tree cannot tell.
  public static func focusIsSecure(tree: Bool?, keyboard: KeyboardGuard) -> Bool {
    switch tree {
    case true?: return true
    case false?: return keyboard.guarded
    case nil: return keyboard != .off
    }
  }

  /// The header of a result that the hands held back for a guarded keyboard. A service that does not know it leaves
  /// it alone, and reads the result as before.
  public static let header = "X-ClawdTime-Hands-Keyboard"
  /// For example `guard=front;holder=Google%20Chrome`. The name is percent-encoded UTF-8. ClawdTime goes with no
  /// name. Nil when the keyboard is not guarded.
  public static func headerValue(_ state: KeyboardGuard, holderName: String?) -> String? {
    guard state.guarded else { return nil }
    var value = "guard=" + state.rawValue
    if state != .own, let name = appName(holderName),
      let encoded = name.addingPercentEncoding(withAllowedCharacters: headerSafe) {
      value += ";holder=" + encoded
    }
    return value
  }
  private static let headerSafe = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789")

  /// What the bar says while the hands wait for a guarded keyboard: which app guards it, and what the person does.
  public static func detail(_ state: KeyboardGuard, holderName: String?) -> String {
    let after = " Then ask me again."
    if state == .own { return "ClawdTime guards the keyboard for a password field. Click outside that field." + after }
    guard let name = appName(holderName) else { return "macOS guards the keyboard for a password field. Click outside that field." + after }
    return "\(name) guards the keyboard for a password field. Click outside that field, or quit and open \(name) again." + after
  }

  /// The name of an app as the bar and the worker say it: one line of letters, numbers and a few signs, at most
  /// 40 characters. Nil when nothing is left.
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
