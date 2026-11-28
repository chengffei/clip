import AppKit
import Carbon
import XCTest
@testable import Clip

final class RecordingInputOverlayTests: XCTestCase {
    private func text(_ keyCode: Int, _ mods: NSEvent.ModifierFlags, _ chars: String?) -> String? {
        RecordingInputOverlay.displayText(keyCode: UInt16(keyCode), modifiers: mods, charactersIgnoringModifiers: chars)
    }

    func testPlainTypingIsNeverShown() {
        XCTAssertNil(text(kVK_ANSI_A, [], "a"))
        XCTAssertNil(text(kVK_ANSI_A, .shift, "A"))
        XCTAssertNil(text(kVK_Space, [], " "))
        XCTAssertNil(text(kVK_ANSI_1, .shift, "!"))
    }

    func testShortcutsShowModifiersInMacOrder() {
        XCTAssertEqual(text(kVK_ANSI_C, .command, "c"), "⌘C")
        XCTAssertEqual(text(kVK_ANSI_4, [.command, .shift], "4"), "⇧⌘4")
        XCTAssertEqual(text(kVK_Space, .control, " "), "⌃Space")
    }

    func testNamedKeysShowWithoutModifiers() {
        XCTAssertEqual(text(kVK_Return, [], "\r"), "↩")
        XCTAssertEqual(text(kVK_Escape, [], "\u{1b}"), "⎋")
        XCTAssertEqual(text(kVK_LeftArrow, .command, nil), "⌘←")
    }
}
