import CoreGraphics
import Foundation
import XCTest
@testable import TaskPanelCore

/// The reads of the real Mac run of 28 Nov, from the panel's log, and the races that a review found in the first rule.
/// Finder: `look_stale why=surface_lost before=source_ready after=ax_focused_window_unavailable`, then `why=surface_found`
/// the other way: only Accessibility failed, and the look stands for the window that the window list still shows. A
/// window that Accessibility names and the window list does not show in front (`ax_quartz_window_mismatch`, also the
/// click into the Apple menu at `steady=true`) can be another tab that the window list, read first, does not show yet:
/// it never stands for a surface. Keys and typed text never rest on the window list.
final class QuartzConfirmationTests: XCTestCase {
  /// A surface as the hands hold it.
  private struct Seen: Equatable { var window = 40 }
  private let finder = 300, other = 400
  private let frame = CGRect(x: 58, y: 92, width: 920, height: 436)
  private let unavailable = "ax_focused_window_unavailable", mismatch = "ax_quartz_window_mismatch"

  private func window(title: String? = "Inbox", alpha: Double? = 1, frame: CGRect? = nil, id: Int = 40) -> DesktopWindowEvidence {
    DesktopWindowEvidence(id: id, pid: finder, title: title, frame: frame ?? self.frame, alpha: alpha)
  }
  /// A status line of the app in front that shows nothing, the window, and a window of another app behind.
  private func rows(title: String? = "Inbox", strip: Double? = 0, alpha: Double? = 1) -> [DesktopWindowEvidence] {
    [DesktopWindowEvidence(id: 41, pid: finder, title: nil, frame: CGRect(x: 58, y: 500, width: 920, height: 28), alpha: strip),
     window(title: title, alpha: alpha),
     DesktopWindowEvidence(id: 50, pid: other, title: "Notes", frame: CGRect(x: 0, y: 40, width: 1200, height: 800), alpha: 1)]
  }
  private func list(_ rows: [DesktopWindowEvidence]? = nil, pid: Int? = nil, menu: Bool = false) -> DesktopQuartzRead {
    DesktopQuartzRead(pid: pid ?? finder, rows: rows ?? self.rows(), menuListed: menu)
  }
  /// What the read that found the surface held: the window list and the title that Accessibility gave.
  private func held(_ list: DesktopQuartzRead? = nil, title: String = "Inbox", axMenu: Bool = false) -> DesktopQuartzReference? {
    DesktopQuartzConfirmation.anchor(windowID: 40, windows: list ?? self.list(), axMenu: axMenu).map { DesktopQuartzReference(anchor: $0, title: title) }
  }
  private func unread(_ reason: String, _ list: DesktopQuartzRead? = nil, axMenu: Bool = false, title: String? = nil,
                      minimized: Bool? = nil) -> DesktopUnreadSurface {
    DesktopUnreadSurface(reason: reason, windows: list ?? self.list(), axMenu: axMenu, axTitle: title, axMinimized: minimized)
  }
  private func stands(_ read: DesktopUnreadSurface, held: DesktopQuartzReference?, for use: DesktopQuartzConfirmation.Use = .look) -> Seen? {
    DesktopQuartzConfirmation.surface(nil, unread: read, reference: Seen(), held: held, for: use)
  }

  func testFinderLookWhoseSecondReadHadNoFocusedWindowKeepsTheSurfaceOfTheFirst() throws {
    // before=source_ready, after=ax_focused_window_unavailable, the window list unchanged, Finder's main window readable.
    var lease = DesktopObservationLease<Seen>()
    let after = stands(unread(unavailable, title: "Inbox", minimized: false), held: held())
    XCTAssertEqual(after, Seen())
    lease.record(try XCTUnwrap(after), at: 10)
    XCTAssertNil(lease.refusal(Seen(), at: 10.4))
    // before=ax_focused_window_unavailable, after=source_ready: the first read's window list confirms the second.
    XCTAssertEqual(stands(unread(unavailable), held: held()), Seen())
  }

  func testAMismatchNeverStandsForASurfaceSoTheAppleMenuClickWaitsForTheNextLook() {
    // input_refused why=no_surface read=ax_quartz_window_mismatch steady=true places=1: refused again, by rule.
    XCTAssertNil(stands(unread(mismatch, title: "Inbox"), held: held(), for: .pointing))
    XCTAssertNil(stands(unread(mismatch, title: "Inbox"), held: held()))
  }

  func testATabThatChangedBeforeTheWindowListShowsItIsNoSurface() {
    // Accessibility already names "Settings"; the window list, read first, still says "Inbox".
    XCTAssertNil(stands(unread(mismatch, title: "Settings"), held: held(), for: .pointing))
    // The same race when Accessibility names no focused window but gives the main window, or the list caught up.
    XCTAssertNil(stands(unread(unavailable, title: "Settings"), held: held(), for: .pointing))
    XCTAssertNil(stands(unread(unavailable, list(rows(title: "Settings"))), held: held(), for: .pointing))
  }

  func testATimeoutOfAccessibilityWhileTypingNeverLetsKeysGo() {
    // Every read in the middle of typed text: ax_focused_window_unavailable, the window list unchanged.
    for _ in 0..<4 { XCTAssertNil(stands(unread(unavailable), held: held(), for: .keys)) }
    // A key or a paste rests on the whole check of Accessibility too. A click on the same screen may go.
    XCTAssertEqual(stands(unread(unavailable), held: held(), for: .pointing), Seen())
  }

  func testAPictureBetweenANavigationAndItsSecondReadIsNoLook() {
    // The first read had no focused window while the page changed: its window list still names the old page. The
    // picture between the reads can show either page, so the look is stale.
    let afterRead = held(list(rows(title: "Settings")), title: "Settings")
    XCTAssertNil(stands(unread(unavailable, list(rows(title: "Inbox"))), held: afterRead))
    // Accessibility gave the main window in the first read, with the old title.
    XCTAssertNil(stands(unread(unavailable, list(rows(title: "Settings")), title: "Inbox"), held: afterRead))
  }

  func testAMinimizedWindowIsNeverConfirmed() {
    XCTAssertNil(stands(unread("ax_minimized_or_unknown"), held: held(), for: .pointing))
    XCTAssertNil(stands(unread(unavailable, minimized: true), held: held(), for: .pointing))
  }

  func testAMenuCountsFromAccessibilityOrFromTheWindowList() {
    // Accessibility names a menu as the focused window before the window list shows it: a menu opened since the look.
    XCTAssertNil(stands(unread("ax_menu_without_window", axMenu: true), held: held(), for: .pointing))
    // The window list shows a menu of the app that the look did not have.
    XCTAssertNil(stands(unread(unavailable, list(menu: true)), held: held(), for: .pointing))
    // The look had the menu from Accessibility, and the read now has it from the window list: the same menu.
    XCTAssertEqual(stands(unread(unavailable, list(menu: true)), held: held(axMenu: true), for: .pointing), Seen())
  }

  func testEachWindowKeepsItsOwnOpacityAndName() {
    // A window in front that began to show, by any amount, and the window itself fading.
    XCTAssertNil(stands(unread(unavailable, list(rows(strip: 0.5))), held: held(list(rows(strip: 0.8))), for: .pointing))
    XCTAssertNil(stands(unread(unavailable, list(rows(alpha: 0.9))), held: held(), for: .pointing))
    XCTAssertNil(stands(unread(unavailable, list(rows(title: nil))), held: held(), for: .pointing))
  }

  func testEachRealChangeOfTheWindowOrWhatLiesInFrontStillGivesNoSurface() {
    let base = rows()
    let banner = DesktopWindowEvidence(id: 60, pid: other, title: "Alert", frame: CGRect(x: 100, y: 100, width: 300, height: 80), alpha: 1)
    let card = DesktopWindowEvidence(id: 61, pid: finder, title: nil, frame: CGRect(x: 100, y: 100, width: 300, height: 80), alpha: 1)
    let changes: [(String, DesktopQuartzRead)] = [
      ("the window moved by one point", list([base[0], window(frame: frame.offsetBy(dx: 1, dy: 0)), base[2]])),
      ("another window at the same place", list([base[0], window(id: 42), base[2]])),
      ("a window of another app came in front", list([banner] + base)),
      ("a window of the app came in front", list([card] + base)),
      ("the window is gone", list([base[0], base[2]])),
      ("another app is in front", list(pid: other)),
    ]
    for (change, read) in changes { XCTAssertNil(stands(unread(unavailable, read), held: held(), for: .pointing), change) }
  }

  func testOnlyTheReasonsOfAccessibilityAloneStand() {
    for reason in DesktopQuartzConfirmation.reasons { XCTAssertEqual(stands(unread(reason), held: held()), Seen(), reason) }
    XCTAssertEqual(DesktopQuartzConfirmation.reasons, [unavailable, "ax_menu_without_window"])
    for reason in [mismatch, "ax_title_unavailable", "ax_frame_unavailable", "ax_minimized_or_unknown", "front_app_changed",
                   "quartz_inventory_incomplete", "window_outside_main_display", "source_scope_unavailable", "not_read"] {
      XCTAssertNil(stands(unread(reason), held: held()), reason)
    }
    XCTAssertNil(stands(unread(unavailable), held: nil))
    XCTAssertNil(DesktopQuartzConfirmation.surface(nil, unread: nil, reference: Seen(), held: held(), for: .look))
    XCTAssertNil(DesktopQuartzConfirmation.surface(nil, unread: unread(unavailable), reference: nil as Seen?, held: held(), for: .look))
    // A read with a surface of its own keeps it: a title that changed between two good reads stays stale.
    XCTAssertEqual(DesktopQuartzConfirmation.surface(Seen(window: 9), unread: nil, reference: Seen(), held: held(), for: .keys), Seen(window: 9))
  }

  func testAConfirmedReadStillAnswersToTheLease() {
    // The lease's age and its use by an earlier input count as for any read.
    var lease = DesktopObservationLease<Seen>()
    lease.record(Seen(), at: 20)
    let current = stands(unread(unavailable), held: held(), for: .pointing)
    XCTAssertNil(lease.refusal(current, at: 20.23))
    XCTAssertEqual(lease.refusal(current, at: 22.5), .expired)
    lease.consume()
    XCTAssertEqual(lease.refusal(current, at: 20.5), .consumed)
  }
}
