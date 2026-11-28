import AppKit
import XCTest
@testable import Clip

@MainActor
final class PinOpacityAndClipboardTests: XCTestCase {
    func testClickThroughDimsOnlyOpaquePins() {
        XCTAssertEqual(PinWindow.effectiveAlpha(opacity: 1, clickThrough: false), 1)
        XCTAssertEqual(PinWindow.effectiveAlpha(opacity: 1, clickThrough: true), PinWindow.clickThroughOpacity)
        XCTAssertEqual(PinWindow.effectiveAlpha(opacity: 0.4, clickThrough: true), 0.4, accuracy: 0.0001)
        XCTAssertEqual(PinWindow.effectiveAlpha(opacity: 0.01, clickThrough: false), 0.1, accuracy: 0.0001)
    }

    func testClickThroughTogglesMouseAndRestores() {
        let window = PinWindow(
            contentRect: NSRect(x: 0, y: 0, width: 100, height: 80),
            styleMask: [.borderless], backing: .buffered, defer: true
        )
        window.pinOpacity = 0.6
        window.setClickThrough(true)
        XCTAssertTrue(window.ignoresMouseEvents)
        XCTAssertEqual(window.alphaValue, 0.6, accuracy: 0.0001)
        window.setClickThrough(false)
        XCTAssertFalse(window.ignoresMouseEvents)
        XCTAssertEqual(window.alphaValue, 0.6, accuracy: 0.0001)
    }

    func testDigitKeysMapToOpacity() throws {
        func key(_ chars: String, _ flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
            try XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                windowNumber: 0, context: nil, characters: chars,
                charactersIgnoringModifiers: chars, isARepeat: false, keyCode: 0
            ))
        }
        XCTAssertEqual(try XCTUnwrap(PinContentView.opacity(forDigitKey: key("3"))), 0.3, accuracy: 0.0001)
        XCTAssertEqual(PinContentView.opacity(forDigitKey: try key("0")), 1)
        XCTAssertNil(PinContentView.opacity(forDigitKey: try key("3", .command)))
        XCTAssertNil(PinContentView.opacity(forDigitKey: try key("x")))
    }

    func testClipboardImageReadsImageDataAndRejectsText() throws {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("clip-test-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }

        pasteboard.clearContents()
        pasteboard.setString("hello", forType: .string)
        XCTAssertNil(PinLauncher.clipboardImage(from: pasteboard))

        let image = NSImage(size: NSSize(width: 12, height: 8))
        image.lockFocus()
        NSColor.red.setFill()
        NSRect(x: 0, y: 0, width: 12, height: 8).fill()
        image.unlockFocus()
        let tiff = try XCTUnwrap(image.tiffRepresentation)
        pasteboard.clearContents()
        pasteboard.setData(tiff, forType: .tiff)
        let read = try XCTUnwrap(PinLauncher.clipboardImage(from: pasteboard))
        XCTAssertEqual(read.size.width, 12, accuracy: 0.5)
    }

    func testClipboardImageIgnoresNonImageFiles() throws {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("clip-test-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("clip-test-\(UUID().uuidString).txt")
        try "x".write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }

        pasteboard.clearContents()
        pasteboard.writeObjects([url as NSURL])
        XCTAssertNil(PinLauncher.clipboardImage(from: pasteboard))
    }
}
