import AppKit
import Carbon
import XCTest
@testable import Clip

/// Ways out that must be findable and safe: stopping a recording, choosing its
/// format, finishing a long screenshot, and getting a closed pin back.
@MainActor
final class WayOutTests: XCTestCase {
    private func makeStatusBar() -> StatusBarController {
        _ = NSApplication.shared
        return StatusBarController(
            onTakeScreenshot: {}, onTakeFullScreenScreenshot: {}, onRecord: {},
            onCopyImageText: {}, onColorPicker: {}, onOpenSettings: {}
        )
    }

    func testMenuOffersStopWhileRecordingAndDimsCaptureCommands() throws {
        let bar = makeStatusBar()
        defer { bar.setMenuBarVisible(false) }
        var stops = 0
        bar.onStopRecording = { stops += 1 }
        XCTAssertFalse(bar.makeMenu().items.contains { $0.title == L10n.recordingStop })
        XCTAssertTrue(try XCTUnwrap(bar.makeMenu().items.first { $0.title == L10n.takeScreenshot }).isEnabled)

        bar.recordingState = .recording
        let menu = bar.makeMenu()
        XCTAssertEqual(menu.items.prefix(3).map(\.title), [L10n.recordingStop, L10n.recordingPause, L10n.recordingDiscard])
        for title in [L10n.takeScreenshot, L10n.takeFullScreenScreenshot, L10n.record, L10n.colorPicker] {
            XCTAssertFalse(try XCTUnwrap(menu.items.first { $0.title == title }).isEnabled, title)
        }
        XCTAssertTrue(try XCTUnwrap(menu.items.first { $0.title == L10n.quitApp }).isEnabled)
        menu.performActionForItem(at: 0)
        XCTAssertEqual(stops, 1)

        bar.recordingState = .paused
        XCTAssertEqual(bar.makeMenu().items[1].title, L10n.recordingResume)
        bar.recordingState = .idle
        XCTAssertEqual(bar.makeMenu().items.first?.title, L10n.takeScreenshot)
    }

    func testEscapeInTheFormatAlertKeepsTheTake() {
        _ = NSApplication.shared
        let timer = Timer(timeInterval: 0.2, repeats: true) { _ in
            MainActor.assumeIsolated {
                guard let window = NSApp.modalWindow, let event = NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, characters: "\u{1B}",
                    charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53
                ) else { return }
                NSApp.postEvent(event, atStart: false)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        defer { timer.invalidate() }
        XCTAssertNotNil(AppDelegate.chooseRecordingFormat())
    }

    func testOnlyReturnFinishesALongScreenshot() throws {
        func key(_ code: Int, _ modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
            try XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: 0, context: nil,
                characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: UInt16(code)
            ))
        }
        XCTAssertTrue(EditWindowController.finishesScrollCapture(try key(kVK_Return)))
        XCTAssertTrue(EditWindowController.finishesScrollCapture(try key(kVK_ANSI_KeypadEnter)))
        for code in [kVK_Space, kVK_PageDown, kVK_PageUp, kVK_DownArrow, kVK_End, kVK_ANSI_J] {
            XCTAssertFalse(EditWindowController.finishesScrollCapture(try key(code)), "key \(code)")
        }
        XCTAssertFalse(EditWindowController.finishesScrollCapture(try key(kVK_Return, .command)))
    }

    func testReturnHotKeyIsGrantedAndReleased() {
        _ = NSApplication.shared
        for _ in 0..<2 {
            XCTAssertTrue(HotkeyManager.shared.registerReturn(callback: {}))
            HotkeyManager.shared.unregisterReturn()
        }
    }

    func testClosedPinComesBackAsItWas() throws {
        _ = NSApplication.shared
        let manager = PinWindowManager.shared
        manager.keepClosedPin(nil)
        defer { manager.keepClosedPin(nil) }
        XCTAssertFalse(manager.canReopenClosedPin)

        let frame = NSRect(origin: NSPoint(x: 200, y: 200), size: NSSize(width: 120, height: 80))
        let pin = PinWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        pin.isReleasedWhenClosed = false
        let content = NSView(frame: NSRect(origin: .zero, size: frame.size))
        pin.contentView = content
        pin.pinOpacity = 0.6
        manager.add(pin)
        pin.orderFrontRegardless()
        pin.setClickThrough(true)

        pin.closeByUser()
        XCTAssertFalse(pin.isVisible)
        XCTAssertFalse(manager.hasClickThroughPins)
        XCTAssertTrue(manager.canReopenClosedPin)

        manager.reopenClosedPin()
        XCTAssertTrue(pin.isVisible)
        XCTAssertTrue(pin.contentView === content)
        XCTAssertEqual(pin.frame, frame)
        XCTAssertEqual(pin.pinOpacity, 0.6)
        XCTAssertFalse(pin.ignoresMouseEvents)
        XCTAssertFalse(manager.canReopenClosedPin)
        pin.dismiss()
        XCTAssertFalse(manager.canReopenClosedPin, "only a pin the user closed is kept")
    }
}
