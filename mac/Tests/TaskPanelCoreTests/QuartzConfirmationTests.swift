import CoreGraphics
import Foundation
import XCTest
@testable import TaskPanelCore

/// The reads of the real Mac run of 28 Nov, in the panel's log. "About This Mac": `input_refused why=no_surface
/// read=ax_quartz_window_mismatch steady=true places=1 age=0.23`. Finder: `look_stale why=surface_lost before=source_ready
/// after=ax_focused_window_unavailable`, then `why=surface_found` the other way. The screen held still: only
/// Accessibility failed for a moment. A read like that stands for the surface of the other read while the window list
/// shows the same window as it was, and never when the window, its place, what lies in front of it or a menu changed.
final class QuartzConfirmationTests: XCTestCase {
  /// A surface as the hands hold it: the window and whether a menu was open over it.
  private struct Seen: Equatable { var window = 40; var menu = false }
  private let finder = 300, other = 400
  private let frame = CGRect(x: 58, y: 92, width: 920, height: 436)
  /// A window of the same app in front that shows nothing, and a window of another app behind.
  private var rows: [DesktopWindowEvidence] {
    [DesktopWindowEvidence(id: 41, pid: finder, title: nil, frame: CGRect(x: 58, y: 500, width: 920, height: 28), alpha: 0),
     DesktopWindowEvidence(id: 40, pid: finder, title: nil, frame: frame, alpha: 1),
     DesktopWindowEvidence(id: 50, pid: other, title: nil, frame: CGRect(x: 0, y: 40, width: 1200, height: 800), alpha: 1)]
  }
  private func read(_ rows: [DesktopWindowEvidence]? = nil, pid: Int? = nil, menu: Bool = false) -> DesktopQuartzRead {
    DesktopQuartzRead(pid: pid ?? finder, rows: rows ?? self.rows, menuShown: menu)
  }
  private func anchor(menu: Bool = false) -> DesktopQuartzAnchor? {
    DesktopQuartzConfirmation.anchor(pid: finder, windowID: 40, read: read(menu: menu))
  }
  private func stands(_ reason: String, _ list: DesktopQuartzRead?, reference: Seen = Seen(), anchor: DesktopQuartzAnchor?) -> Seen? {
    DesktopQuartzConfirmation.surface(nil, reason: reason, read: list, reference: reference, anchor: anchor)
  }

  func testFinderLookWhoseSecondReadLostTheFocusedWindowKeepsItsSurface() throws {
    // before=source_ready, after=ax_focused_window_unavailable, the window list unchanged.
    var lease = DesktopObservationLease<Seen>()
    let before: Seen? = Seen()
    let after = DesktopQuartzConfirmation.surface(nil, reason: "ax_focused_window_unavailable", read: read(), reference: before,
                                                  anchor: anchor())
    XCTAssertEqual(after, before)
    lease.record(try XCTUnwrap(after), at: 10)
    XCTAssertNil(lease.refusal(Seen(), at: 10.4))
  }

  func testFinderLookWhoseFirstReadHadNoFocusedWindowKeepsTheSurfaceOfTheSecond() {
    // before=ax_focused_window_unavailable, after=source_ready: the first read's window list confirms the second.
    let after: Seen? = Seen()
    let before = DesktopQuartzConfirmation.surface(nil, reason: "ax_focused_window_unavailable", read: read(), reference: after,
                                                   anchor: anchor())
    XCTAssertEqual(before, after)
  }

  func testAClickIntoTheOpenAppleMenuGoesWhenOnlyAccessibilityMismatched() {
    // The look 0.23 s before held the window under the open menu. The read for the click: ax_quartz_window_mismatch.
    var lease = DesktopObservationLease<Seen>()
    let look = Seen(menu: true)
    lease.record(look, at: 20)
    let current = stands("ax_quartz_window_mismatch", read(menu: true), reference: look, anchor: anchor(menu: true))
    XCTAssertEqual(current, look)
    XCTAssertNil(lease.refusal(current, at: 20.23))
  }

  func testEachRealChangeStillGivesNoSurface() {
    let reason = "ax_quartz_window_mismatch"
    var moved = rows; moved[1] = DesktopWindowEvidence(id: 40, pid: finder, title: nil, frame: frame.offsetBy(dx: 1, dy: 0), alpha: 1)
    var replaced = rows; replaced[1] = DesktopWindowEvidence(id: 42, pid: finder, title: nil, frame: frame, alpha: 1)
    let banner = DesktopWindowEvidence(id: 60, pid: other, title: nil, frame: CGRect(x: 100, y: 100, width: 300, height: 80), alpha: 1)
    let card = DesktopWindowEvidence(id: 61, pid: finder, title: nil, frame: CGRect(x: 100, y: 100, width: 300, height: 80), alpha: 1)
    var showing = rows; showing[0] = DesktopWindowEvidence(id: 41, pid: finder, title: nil, frame: rows[0].frame, alpha: 1)
    let changes: [(String, DesktopQuartzRead)] = [
      ("the window moved by one point", read(moved)),
      ("another window at the same place", read(replaced)),
      ("a window of another app came in front", read([banner] + rows)),
      ("a window of the app came in front", read([card] + rows)),
      ("a window in front began to show", read(showing)),
      ("the window is gone", read([rows[0], rows[2]])),
      ("a menu of the app opened", read(menu: true)),
      ("another app is in front", read(pid: other)),
    ]
    for (change, list) in changes { XCTAssertNil(stands(reason, list, anchor: anchor()), change) }
    // A menu that was open at the look and closed since: the next key would go elsewhere.
    XCTAssertNil(stands(reason, read(menu: false), reference: Seen(menu: true), anchor: anchor(menu: true)))
  }

  func testOnlyAReasonOfAccessibilityAloneStandsForTheOtherRead() {
    for reason in DesktopQuartzConfirmation.accessibilityReasons { XCTAssertEqual(stands(reason, read(), anchor: anchor()), Seen(), reason) }
    for reason in ["front_app_changed", "front_app_or_display_unavailable", "quartz_inventory_unavailable", "quartz_inventory_incomplete",
                   "window_outside_main_display", "source_scope_unavailable", "not_read"] {
      XCTAssertNil(stands(reason, read(), anchor: anchor()), reason)
    }
    // No window list in the read, or none at the reference: nothing to confirm.
    XCTAssertNil(stands("ax_focused_window_unavailable", nil, anchor: anchor()))
    XCTAssertNil(stands("ax_focused_window_unavailable", read(), anchor: nil))
    XCTAssertNil(DesktopQuartzConfirmation.surface(nil, reason: "ax_focused_window_unavailable", read: read(), reference: nil as Seen?,
                                                   anchor: anchor()))
  }

  func testAReadWithASurfaceOfItsOwnKeepsItSoATitleThatChangedStaysStale() {
    // look_stale why=title: both reads had a surface. The second one stands, and the look compares the two.
    let second = Seen(window: 40, menu: true)
    XCTAssertEqual(DesktopQuartzConfirmation.surface(second, reason: "source_ready", read: read(), reference: Seen(), anchor: anchor()), second)
  }

  func testTheAnchorIsTheWindowListOfTheWindowAndOfWhatLiesInFrontOfIt() throws {
    let value = try XCTUnwrap(anchor())
    XCTAssertEqual(value.frame, frame)
    XCTAssertEqual(value.front, [DesktopFrontRow(id: 41, pid: finder, frame: rows[0].frame, shows: false)])
    XCTAssertNil(DesktopQuartzConfirmation.anchor(pid: finder, windowID: 50, read: read()))
    XCTAssertNil(DesktopQuartzConfirmation.anchor(pid: finder, windowID: 40, read: read(pid: other)))
  }
}
