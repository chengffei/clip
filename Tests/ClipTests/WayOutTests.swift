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

    func testMenuAlwaysListsTheWaysBack() throws {
        let bar = makeStatusBar()
        defer { bar.setMenuBarVisible(false) }
        func item(_ title: String) throws -> NSMenuItem { try XCTUnwrap(bar.makeMenu().items.first { $0.title == title }) }
        XCTAssertFalse(try item(L10n.restoreDiscardedEdit).isEnabled)
        XCTAssertFalse(try item(L10n.pinRestoreMouse).isEnabled)
        bar.canRestoreDiscardedEdit = true
        XCTAssertTrue(try item(L10n.restoreDiscardedEdit).isEnabled)
        bar.recordingState = .recording
        XCTAssertFalse(try item(L10n.restoreDiscardedEdit).isEnabled)
    }

    func testToastWithAnActionStaysClickableAndRunsItOnce() throws {
        _ = NSApplication.shared
        defer { ToastWindow.dismiss() }
        ToastWindow.show(message: "plain")
        XCTAssertTrue(try XCTUnwrap(ToastWindow.currentForTesting).ignoresMouseEvents)

        var runs = 0
        ToastWindow.show(message: L10n.editDiscardedToast, duration: 0.1, action: .init(title: L10n.restoreAction) { runs += 1 })
        RunLoop.main.run(until: Date().addingTimeInterval(0.8))
        let toast = try XCTUnwrap(ToastWindow.currentForTesting)
        XCTAssertTrue(toast.isVisible, "stays longer than a plain toast")
        let button = try XCTUnwrap(toast.actionButtonForTesting)
        let content = try XCTUnwrap(toast.contentView)
        let center = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: content)
        XCTAssertTrue(content.hitTest(center) === button)
        if let dir = ProcessInfo.processInfo.environment["CLIP_SNAPSHOT_DIR"] {
            let rep = try XCTUnwrap(content.bitmapImageRepForCachingDisplay(in: content.bounds))
            content.cacheDisplay(in: content.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(dir)/toast-action.png"))
        }
        button.performClick(nil)
        XCTAssertEqual(runs, 1)
        XCTAssertFalse(toast.isVisible)
    }

    func testRevealIsNotOfferedWhenFinderAlreadyShowsFiles() {
        let saved = Defaults.autoRevealSavedFiles
        defer { Defaults.autoRevealSavedFiles = saved }
        let url = URL(fileURLWithPath: "/tmp/x.png")
        Defaults.autoRevealSavedFiles = true
        XCTAssertNil(ToastWindow.Action.reveal(url))
        Defaults.autoRevealSavedFiles = false
        XCTAssertNotNil(ToastWindow.Action.reveal(url))
    }

    func testEscapeKeepsARecordingRunningInsteadOfQuitting() {
        XCTAssertFalse(pressingEscape { AppDelegate.confirmQuitWhileRecording() })
    }

    /// The keys offered before a selection must not mean something else after it.
    func testSelectionKeysDoNotCollideWithEditorTools() {
        let editorKeys = ([EditorShortcutAction.select, .shapeFill] + ToolbarItemID.allCases.map { .toolbar($0) })
            .compactMap(\.defaultBinding).filter { $0.modifiers == 0 }.map(\.keyCode)
        for key in [kVK_ANSI_S, kVK_ANSI_B, kVK_ANSI_G] {
            XCTAssertFalse(editorKeys.contains(UInt32(key)), "key \(key)")
        }
    }

    func testMoreMenuPutsShortcutsInTheShortcutColumn() throws {
        let menu = ToolbarView(items: [], overflow: [.pin, .undo]).makeMenu(for: [.pin, .undo])
        XCTAssertEqual(menu.items.map(\.title), [ToolbarItemID.pin.localizedTitle, ToolbarItemID.undo.localizedTitle])
        XCTAssertEqual(menu.items.map(\.keyEquivalent), ["p", "z"])
        XCTAssertEqual(menu.items.map(\.keyEquivalentModifierMask), [[], .command])
    }

    func testEscapeInTheFormatAlertKeepsTheTake() {
        XCTAssertNotNil(pressingEscape { AppDelegate.chooseRecordingFormat() })
    }

    private func pressingEscape<T>(during body: () -> T) -> T {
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
        return body()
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
