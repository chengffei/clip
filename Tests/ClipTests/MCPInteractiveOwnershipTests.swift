import AppKit
import XCTest
@testable import Clip

/// While an AI client waits for a capture, only the capture opened for it may
/// answer. Older edits and pins the user finishes meanwhile stay private.
@MainActor
final class MCPInteractiveOwnershipTests: XCTestCase {
    private var answers: [NSImage?] = []

    override func tearDown() {
        ToastWindow.dismiss()
        super.tearDown()
    }

    func testEditingAPinDoesNotAnswerTheAI() throws {
        let app = makeApp()
        XCTAssertTrue(app.startMCPInteractiveCapture { self.answers.append($0) })
        openPinEdit(in: app)
        try XCTUnwrap(app.overlayForTesting).cancel()
        XCTAssertTrue(answers.isEmpty)
        app.abandonMCPInteractive()
        XCTAssertEqual(answers.count, 1)
        XCTAssertNil(answers[0])
        app.abandonMCPInteractive()
        XCTAssertEqual(answers.count, 1)
    }

    func testADiscardedEditIsNotOfferedToTheAI() throws {
        guard AppPermissions.screenRecordingGranted else { throw XCTSkip("needs Screen Recording") }
        let app = makeApp()
        openPinEdit(in: app)
        let overlay = try XCTUnwrap(app.overlayForTesting)
        overlay.selectionMaskDidDoubleClick(inView: try XCTUnwrap(overlay.activeSelectionViews.first))
        XCTAssertNil(app.overlayForTesting, "discarded")

        XCTAssertTrue(app.startMCPInteractiveCapture { self.answers.append($0) })
        app.handleTrigger()
        let forAI = try XCTUnwrap(app.overlayForTesting)
        XCTAssertFalse(forAI.hasActiveEditor, "a new selection, not the old edit")
        forAI.cancel()
        XCTAssertEqual(answers.count, 1)
        XCTAssertNil(answers[0])

        app.handleTrigger()
        let fresh = try XCTUnwrap(app.overlayForTesting)
        XCTAssertFalse(fresh.hasActiveEditor, "every trigger takes a new screenshot")
        XCTAssertNotNil(fresh.onRestoreDiscardedEdit)
        fresh.cancel()
        fresh.onRestoreDiscardedEdit?()
        let resumed = try XCTUnwrap(app.overlayForTesting)
        XCTAssertTrue(resumed.hasActiveEditor, "the edit is still there for the user")
        resumed.cancel()
        XCTAssertEqual(answers.count, 1)
    }

    func testAnImageFinishedAfterTheClientLeftStaysWithTheUser() throws {
        guard AppPermissions.screenRecordingGranted else { throw XCTSkip("needs Screen Recording") }
        let app = makeApp()
        var waiting = true
        XCTAssertTrue(app.startMCPInteractiveCapture(isWaiting: { waiting }) { self.answers.append($0) })
        app.handleTrigger()
        let overlay = try XCTUnwrap(app.overlayForTesting)
        XCTAssertNotNil(overlay.cursorChipOverride)
        waiting = false
        overlay.cancel()
        XCTAssertEqual(answers.count, 1)
        XCTAssertNil(answers[0])
        XCTAssertNil(overlay.cursorChipOverride)
    }

    func testOnlyTheNamedRequestIsAbandoned() {
        let app = makeApp()
        let id = UUID()
        XCTAssertTrue(app.startMCPInteractiveCapture(id: id) { self.answers.append($0) })
        app.abandonMCPInteractive(id: UUID())
        XCTAssertTrue(answers.isEmpty)
        app.abandonMCPInteractive(id: id)
        XCTAssertEqual(answers.count, 1)
    }

    private func makeApp() -> AppDelegate {
        _ = NSApplication.shared
        answers = []
        return AppDelegate()
    }

    private func openPinEdit(in app: AppDelegate) {
        let image = NSImage(size: NSSize(width: 200, height: 120), flipped: false) {
            NSColor.systemTeal.setFill(); $0.fill(); return true
        }
        XCTAssertTrue(app.handlePinnedImageEditRequest(image, beforePresent: {}, afterEdit: { _ in }))
    }
}
