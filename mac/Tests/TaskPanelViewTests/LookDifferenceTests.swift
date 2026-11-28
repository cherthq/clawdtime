import AppKit
import ApplicationServices
import XCTest
@testable import ClawdTimeTaskPanel
import TaskPanelCore

/// The panel's log names the first part in which the look and the read just before an input differ. No window is read
/// here: the surfaces are made up, and the element of each is the application element of a made-up process number.
final class LookDifferenceTests: XCTestCase {
  private func surface(pid: pid_t = 300, title: String = "Notes", frame: CGRect = CGRect(x: 58, y: 92, width: 920, height: 436),
                       windowID: Int = 40, ordinary: Bool = true, covers: [DesktopCover] = [], menu: Bool = false,
                       field: Bool = false) -> HandsDesktop.Surface {
    HandsDesktop.Surface(pid: pid, window: AXUIElementCreateApplication(pid), title: title, frame: frame, windowID: windowID,
      displayID: 1, map: ScreenMap(width: 1512, height: 982, scale: 2)!, ordinary: ordinary, fullScreen: false,
      fullScreenConfirmed: false, covers: covers, menu: menu, field: field)
  }

  func testEachPartOfTheLookHasItsOwnName() {
    let look = surface().look
    XCTAssertNil(HandsDesktop.Surface.Look.difference(look, surface().look))
    XCTAssertNil(HandsDesktop.Surface.Look.difference(nil, nil))
    XCTAssertEqual(HandsDesktop.Surface.Look.difference(look, nil), "surface_lost")
    XCTAssertEqual(HandsDesktop.Surface.Look.difference(nil, look), "surface_found")
    XCTAssertEqual(HandsDesktop.Surface.Look.difference(look, surface(pid: 301).look), "pid")
    XCTAssertEqual(HandsDesktop.Surface.Look.difference(look, surface(title: "Notes 2").look), "title")
    XCTAssertEqual(HandsDesktop.Surface.Look.difference(look, surface(frame: CGRect(x: 60, y: 92, width: 920, height: 436)).look), "frame")
    XCTAssertEqual(HandsDesktop.Surface.Look.difference(look, surface(windowID: 41).look), "window_number")
    // An answer of Accessibility that did not come in time reads as another kind of window.
    XCTAssertEqual(HandsDesktop.Surface.Look.difference(look, surface(ordinary: false).look), "ordinary")
    XCTAssertEqual(HandsDesktop.Surface.Look.difference(look, surface(covers: [DesktopCover(id: 7, frame: .init(x: 80, y: 120, width: 300, height: 200))]).look), "covers")
    XCTAssertEqual(HandsDesktop.Surface.Look.difference(look, surface(menu: true).look), "menu")
    XCTAssertEqual(HandsDesktop.Surface.Look.difference(look, surface(field: true).look), "field")
  }

  func testTheNameAgreesWithTheEqualityOfTheLease() {
    let looks = [surface().look, surface(title: "Other").look, surface(ordinary: false).look, surface(menu: true).look, surface(windowID: 9).look]
    for one in looks {
      for other in looks { XCTAssertEqual(HandsDesktop.Surface.Look.difference(one, other) == nil, one == other) }
    }
  }
}
