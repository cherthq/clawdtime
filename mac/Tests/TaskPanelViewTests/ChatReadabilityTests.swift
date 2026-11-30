import AppKit
import XCTest
@testable import ClawdTimeTaskPanel
import TaskPanelCore

/// The chat stays readable in both themes, also right after the person switches the theme, and a new
/// message adds one row without building the others again. The view is built off screen: no window is shown.
@MainActor
final class ChatReadabilityTests: XCTestCase {
  private let asked = "Find the Stonepad listing on the news site"
  private let answered = "I am searching the news site for Stonepad now."

  private func transcript(_ count: Int) -> [ChatTranscript.Message] {
    var messages: [ChatTranscript.Message] = []
    for index in 0..<count {
      let mine = index.isMultiple(of: 2)
      let text: String
      if index == 0 { text = asked } else if index == 1 { text = answered } else { text = (mine ? "Request " : "Answer ") + String(index) }
      messages.append(ChatTranscript.Message(role: mine ? "user" : "assistant", text: text, at: Double(index), via: "chat"))
    }
    return messages
  }

  private func labels(in view: NSView) -> [NSTextField] {
    view.subviews.flatMap { ($0 as? NSTextField).map { [$0] } ?? labels(in: $0) }
  }

  private func draw(_ chat: ChatView, _ appearance: NSAppearance) throws -> NSBitmapImageRep {
    chat.frame.size.height = chat.fittingHeight
    chat.layoutSubtreeIfNeeded()
    let bitmap = try XCTUnwrap(chat.bitmapImageRepForCachingDisplay(in: chat.bounds))
    appearance.performAsCurrentDrawingAppearance { chat.cacheDisplay(in: chat.bounds, to: bitmap) }
    return bitmap
  }

  /// The color drawn at a point of the chat, in its own coordinates.
  private func color(_ bitmap: NSBitmapImageRep, at point: NSPoint, in chat: ChatView) throws -> RGB {
    let scale = CGFloat(bitmap.pixelsWide) / chat.bounds.width
    let x = Int(point.x * scale), y = Int((chat.bounds.height - point.y) * scale)
    let raw = try XCTUnwrap(bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
    return RGB(red: Double(raw.redComponent), green: Double(raw.greenComponent), blue: Double(raw.blueComponent))
  }

  /// The bug of the theme switch: the person's bubble kept the color of the theme that was current when its
  /// row was made, while its words took the theme of the panel. Near white words stood on a cream bubble.
  func testThePersonsBubbleTakesThePanelsThemeAlsoWhenTheRowWasMadeUnderTheOtherTheme() throws {
    let folder = ProcessInfo.processInfo.environment["CLAWDTIME_PANEL_SHOTS"].map { URL(fileURLWithPath: $0, isDirectory: true) }
    if let folder { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
    for dark in [true, false] {
      let appearance = try XCTUnwrap(NSAppearance(named: dark ? .darkAqua : .aqua))
      let stale = try XCTUnwrap(NSAppearance(named: dark ? .aqua : .darkAqua))
      let chat = ChatView(frame: NSRect(x: 0, y: 0, width: ChatView.width, height: 400))
      let window = NSWindow(contentRect: chat.frame, styleMask: [.borderless], backing: .buffered, defer: false)
      window.appearance = appearance
      window.contentView = chat
      var model = ChatModel(); model.messages = transcript(4)
      // The rows are made while the app still holds the theme from before the switch.
      stale.performAsCurrentDrawingAppearance { chat.render(model) }
      let bitmap = try draw(chat, appearance)
      try folder.map { try bitmap.representation(using: .png, properties: [:])?.write(to: $0.appendingPathComponent("chat-switched-\(dark ? "dark" : "light").png")) }

      let words = try XCTUnwrap(labels(in: chat).first { $0.stringValue == asked })
      let bubble = try XCTUnwrap(words.superview)
      // A point of the bubble beside its words.
      let ground = try color(bitmap, at: bubble.convert(NSPoint(x: 4, y: bubble.bounds.midY), to: chat), in: chat)
      let ink = DesignTokens.value(.label, dark: dark)
      let ratio = RGB.contrast(ink, ground)
      XCTAssertGreaterThanOrEqual(ratio, 4.5, "dark \(dark): the words on the bubble have \(ratio):1")
      // The bubble stands apart from the panel behind it.
      let panel = try color(bitmap, at: NSPoint(x: 6, y: chat.bounds.midY), in: chat)
      XCTAssertGreaterThanOrEqual(RGB.contrast(ground, panel), 1.15, "dark \(dark): the bubble is lost in the panel")
    }
  }

  /// A new message adds its own row. The rows that show already stay as they are: nothing is measured again.
  func testANewMessageAddsOneRowAndKeepsTheRowsThatShowAlready() throws {
    let chat = ChatView(frame: NSRect(x: 0, y: 0, width: ChatView.width, height: 400))
    var model = ChatModel(); model.messages = transcript(3)
    chat.render(model)
    let before = labels(in: chat).filter { $0.isSelectable }
    XCTAssertEqual(before.count, 3)
    model.messages = transcript(4)
    chat.render(model)
    let after = labels(in: chat).filter { $0.isSelectable }
    XCTAssertEqual(after.count, 4)
    for (index, label) in before.enumerated() { XCTAssertTrue(after[index] === label, "row \(index) was made again") }
    // The person's message, once the service holds it, stays one row: the faded copy goes away.
    model.pending = "Request 4"
    chat.render(model)
    XCTAssertEqual(labels(in: chat).filter { $0.isSelectable }.map(\.stringValue).filter { $0 == "Request 4" }.count, 1)
    model.messages = transcript(5); model.pending = nil
    chat.render(model)
    let held = labels(in: chat).filter { $0.isSelectable }
    XCTAssertEqual(held.map(\.stringValue), transcript(5).map(\.text))
    for (index, label) in after.enumerated() { XCTAssertTrue(held[index] === label, "row \(index) was made again") }
  }

  /// Messages of one speaker stand close together; a new speaker starts with more room.
  func testTheTurnsOfTheConversationAreSpacedApart() throws {
    let chat = ChatView(frame: NSRect(x: 0, y: 0, width: ChatView.width, height: 400))
    var model = ChatModel()
    model.messages = [
      .init(role: "user", text: "Open the notes", at: 1, via: "chat"),
      .init(role: "assistant", text: "Opening them.", at: 2, via: "chat"),
      .init(role: "assistant", text: "They are open.", at: 3, via: "chat"),
      .init(role: "user", text: "Thanks", at: 4, via: "chat"),
    ]
    chat.render(model)
    chat.frame.size.height = chat.fittingHeight
    chat.layoutSubtreeIfNeeded()
    let rows: [NSView] = labels(in: chat).filter { $0.isSelectable }.compactMap { $0.superview?.superview }
    XCTAssertEqual(rows.count, 4)
    func gap(_ upper: NSView, _ lower: NSView) -> CGFloat {
      let a = upper.convert(upper.bounds, to: chat), b = lower.convert(lower.bounds, to: chat)
      return a.minY - b.maxY
    }
    let sameSpeaker = gap(rows[1], rows[2]), newSpeaker = gap(rows[0], rows[1])
    XCTAssertLessThan(sameSpeaker, newSpeaker)
    XCTAssertGreaterThanOrEqual(newSpeaker, 14)
  }
}
