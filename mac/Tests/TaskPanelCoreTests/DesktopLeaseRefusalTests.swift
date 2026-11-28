import CoreGraphics
import Foundation
import XCTest
@testable import TaskPanelCore

/// A menu item of the Apple menu and the controls of a Finder window got `stale_observation` at every click and key,
/// while every look around them worked. `stale_observation` comes from five different parts of the lease, and the
/// panel said none of them. These rules name the part, so that the panel's log says which one held the input back.
final class DesktopLeaseRefusalTests: XCTestCase {
  private struct Look: Equatable { var window = 40; var menu = false }

  func testEachPartOfTheLeaseThatRefusesHasItsOwnName() {
    var lease = DesktopObservationLease<Look>()
    let look = Look()
    // The read just before the input found no window: no look can permit it.
    XCTAssertEqual(lease.refusal(nil, at: 1), .noSurface)
    // No look was recorded: the last look had no surface, or a change retired it.
    XCTAssertEqual(lease.refusal(look, at: 1), .noLook)
    lease.record(look, at: 1)
    XCTAssertNil(lease.refusal(look, at: 1.5))
    XCTAssertEqual(lease.refusal(nil, at: 1.5), .noSurface)
    // Another window, or the menu that the look saw has closed.
    XCTAssertEqual(lease.refusal(Look(window: 41), at: 1.5), .changed)
    XCTAssertEqual(lease.refusal(Look(menu: true), at: 1.5), .changed)
    // Older than the lease allows, or a clock that went back.
    XCTAssertNil(lease.refusal(look, at: 1 + DesktopObservationLease<Look>.maxAge))
    XCTAssertEqual(lease.refusal(look, at: 3.01), .expired)
    XCTAssertEqual(lease.refusal(look, at: 0.5), .expired)
    XCTAssertEqual(lease.refusal(look, at: .nan), .expired)
    // An input went out on the look.
    lease.consume()
    XCTAssertEqual(lease.refusal(look, at: 1.5), .consumed)
    // A change of the app in front or of the desktop.
    lease.record(look, at: 2)
    lease.invalidate()
    XCTAssertEqual(lease.refusal(look, at: 2.1), .noLook)
  }

  func testPermitsIsExactlyNoRefusal() {
    var lease = DesktopObservationLease<Look>()
    let probes: [(Look?, TimeInterval)] = [(nil, 1), (Look(), 1), (Look(), 1.9), (Look(), 3.5), (Look(window: 9), 1.2), (Look(), -1)]
    func check() { for (value, at) in probes { XCTAssertEqual(lease.permits(value, at: at), lease.refusal(value, at: at) == nil) } }
    check()
    lease.record(Look(), at: 1); check()
    lease.consume(); check()
    lease.record(Look(), at: 1); lease.retire(); check()
  }

  func testTheAgeIsThatOfTheLookTheLeaseHolds() {
    var lease = DesktopObservationLease<Look>()
    XCTAssertNil(lease.age(at: 5))
    lease.record(Look(), at: 2)
    XCTAssertEqual(lease.age(at: 4.5), 2.5)
    lease.consume()
    XCTAssertNil(lease.age(at: 4.5))
    lease.record(Look(), at: 5)
    lease.invalidate()
    XCTAssertNil(lease.age(at: 6))
  }

  func testAMenuOfAnotherProcessTellsTheAppsOwnMenuFromOneThatIsNot() {
    let display = CGRect(x: 0, y: 0, width: 1512, height: 982)
    let app = 300, own = 501, other = 88
    let menuFrame = CGRect(x: 8, y: 33, width: 260, height: 420)
    let window = ListedWindow(id: 40, layer: 0, owner: app, frame: CGRect(x: 58, y: 92, width: 920, height: 436))
    let statusItem = ListedWindow(id: 26, layer: 25, owner: other, frame: CGRect(x: 1120, y: 0, width: 38, height: 33))
    // A menu at the level of menus that the app in front does not own: the probe of the desktop names it.
    XCTAssertTrue(DesktopWindowVisibility.otherMenuShown([ListedWindow(id: 91, layer: 101, owner: other, frame: menuFrame), window],
                                                         pid: app, own: own, display: display))
    XCTAssertTrue(DesktopWindowVisibility.otherMenuShown([ListedWindow(id: 92, layer: 101, owner: nil, frame: menuFrame)],
                                                         pid: app, own: own, display: display))
    // The app's own menu is `menuShown`, and ClawdTime's own windows never count.
    let ownMenu = [ListedWindow(id: 93, layer: 101, owner: app, frame: menuFrame), window]
    XCTAssertFalse(DesktopWindowVisibility.otherMenuShown(ownMenu, pid: app, own: own, display: display))
    XCTAssertTrue(DesktopWindowVisibility.menuShown(ownMenu, pid: app, display: display))
    XCTAssertFalse(DesktopWindowVisibility.otherMenuShown([ListedWindow(id: 94, layer: 101, owner: own, frame: menuFrame)],
                                                          pid: app, own: own, display: display))
    // An icon of the menu bar, a row with no place and a menu off the display are no open menu.
    XCTAssertFalse(DesktopWindowVisibility.otherMenuShown([statusItem, window], pid: app, own: own, display: display))
    XCTAssertFalse(DesktopWindowVisibility.otherMenuShown([ListedWindow(id: 95, layer: 101, owner: other, frame: nil)],
                                                          pid: app, own: own, display: display))
    XCTAssertFalse(DesktopWindowVisibility.otherMenuShown([ListedWindow(id: 96, layer: 101, owner: other,
      frame: CGRect(x: 2000, y: 40, width: 200, height: 300))], pid: app, own: own, display: display))
  }

  func testTheDesktopCheckGivesTheReasonOfTheInputReadOnlyWhenItHasOne() throws {
    var snapshot = PanelDesktopSnapshot()
    let plain = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(snapshot)) as? [String: Any])
    XCTAssertNil(plain["inputReason"])
    snapshot.inputReason = "ax_menu_without_window"
    let read = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(snapshot)) as? [String: Any])
    XCTAssertEqual(read["inputReason"] as? String, "ax_menu_without_window")
  }
}
