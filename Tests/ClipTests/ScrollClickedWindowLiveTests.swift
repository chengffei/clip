import AppKit
import XCTest
@testable import Clip

/// The whole long screenshot flow on a clicked window that looks like a WeChat
/// mini program: rounded corners, a fixed title bar, content scrolling under
/// it (2026-12-26). Needs screen recording permission; CLIP_LIVE_CAPTURE=1.
/// Run with `-c release -Xswiftc -enable-testing`: debug drops frames.
final class ScrollClickedWindowLiveTests: XCTestCase {
    private final class Rows: NSView {
        static let rowHeight: CGFloat = 40
        static let count = 50
        override var isFlipped: Bool { true }
        override func draw(_ dirtyRect: NSRect) {
            for row in 0..<Self.count {
                (row % 2 == 0 ? NSColor.white : NSColor(white: 0.93, alpha: 1)).setFill()
                NSRect(x: 0, y: CGFloat(row) * Self.rowHeight, width: bounds.width, height: Self.rowHeight).fill()
                NSString(string: "第 \(row) 行  矫正视力 \(row * 37 % 101)").draw(
                    at: NSPoint(x: 30, y: CGFloat(row) * Self.rowHeight + 10),
                    withAttributes: [.font: NSFont.systemFont(ofSize: 15), .foregroundColor: NSColor.black])
            }
        }
    }

    @MainActor
    func testClickedWindowStitchesWholePage() throws {
        guard ProcessInfo.processInfo.environment["CLIP_LIVE_CAPTURE"] != nil else { return }
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let screen = try XCTUnwrap(NSScreen.main)
        let size = NSSize(width: 414, height: 600), header: CGFloat = 64
        let frame = NSRect(x: screen.frame.minX + 200, y: screen.frame.minY + 160, width: size.width, height: size.height)
        let page = NSWindow(contentRect: frame, styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        page.isReleasedWhenClosed = false
        page.titlebarAppearsTransparent = true
        page.titleVisibility = .hidden
        page.level = .floating
        page.setFrame(frame, display: true)
        let content = NSView(frame: NSRect(origin: .zero, size: size))
        content.wantsLayer = true
        content.layer?.backgroundColor = NSColor.systemIndigo.cgColor
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: size.width, height: size.height - header))
        let rows = Rows(frame: NSRect(x: 0, y: 0, width: size.width, height: CGFloat(Rows.count) * Rows.rowHeight))
        scroll.documentView = rows
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .legacy
        content.addSubview(scroll)
        page.contentView = content
        page.orderFrontRegardless()

        let overlay = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        overlay.isReleasedWhenClosed = false
        overlay.isOpaque = false
        overlay.backgroundColor = .clear
        overlay.level = .statusBar
        let selection = SelectionView(frame: NSRect(origin: .zero, size: screen.frame.size))
        overlay.contentView = selection
        let viewRect = frame.offsetBy(dx: -screen.frame.minX, dy: -screen.frame.minY)
        selection.updateSelectionRect(viewRect)
        overlay.orderFrontRegardless()
        defer { page.orderOut(nil); overlay.orderOut(nil) }

        let captureRect = CGRect(x: frame.minX, y: NSScreen.screens[0].frame.height - frame.maxY, width: size.width, height: size.height)
        let controller = EditWindowController(
            captureRect: captureRect, screen: screen, selectionRect: frame, selectionViewRect: viewRect,
            hostSelectionView: selection, windowBaseImage: NSImage(size: size), isWindowCapture: true,
            onRecordingSelection: { _, _, _ in }, onComplete: { _ in }
        )
        controller.show()
        defer { controller.tearDown() }
        controller.beginScrollCaptureSoon()
        RunLoop.main.run(until: Date().addingTimeInterval(1.5))

        let end = rows.frame.height - scroll.contentView.bounds.height
        var y: CGFloat = 0
        while y < end {
            y = min(end, y + 12)
            scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
            scroll.reflectScrolledClipView(scroll.contentView)
            RunLoop.main.run(until: Date().addingTimeInterval(0.016))
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        // Before finishing, the thumbnail already shows the page to its end.
        let preview = try XCTUnwrap(app.windows.first { $0 is ScrollPreviewWindow && $0.isVisible })
        XCTAssertEqual(preview.frame.height / preview.frame.width, (header + rows.frame.height) / size.width, accuracy: 0.03)
        if let dir = ProcessInfo.processInfo.environment["CLIP_SNAPSHOT_DIR"] {
            let shown = try XCTUnwrap((preview.contentView as? NSImageView)?.image)
            try shown.pngDataPreservingBacking()?.write(to: URL(fileURLWithPath: "\(dir)/preview.png"))
        }
        controller.confirmFromKeyboard()
        let deadline = Date().addingTimeInterval(15)
        while controller.isWindowCapture, Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }

        XCTAssertFalse(controller.isWindowCapture, "no long image reached the editor")
        let document = try XCTUnwrap(controller.canvasForTesting)
        let image = try XCTUnwrap(document.resolveBaseImageForEditing())
        XCTAssertEqual(image.size.width, size.width, accuracy: 1)
        XCTAssertEqual(image.size.height, header + rows.frame.height, accuracy: 1)
        if let dir = ProcessInfo.processInfo.environment["CLIP_SNAPSHOT_DIR"] {
            try image.pngDataPreservingBacking()?.write(to: URL(fileURLWithPath: "\(dir)/clicked-window.png"))
        }
    }
}
