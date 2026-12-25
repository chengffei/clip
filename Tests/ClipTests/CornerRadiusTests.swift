import AppKit
import XCTest

@testable import Clip

final class CornerRadiusTests: XCTestCase {
    private var savedShadow = false
    private var savedLast = 12.0
    private var windows: [NSWindow] = []

    override func setUp() {
        _ = NSApplication.shared
        savedShadow = Defaults.windowShadowEnabled
        savedLast = Defaults.lastCornerRadius
        Defaults.windowShadowEnabled = false
    }

    override func tearDown() {
        Defaults.windowShadowEnabled = savedShadow
        Defaults.lastCornerRadius = savedLast
        windows.forEach { $0.contentView = nil }
        windows = []
    }

    // MARK: Export

    func testRegionStartsSquareAndTakesARadius() throws {
        let editor = try makeEditor(window: false)
        XCTAssertEqual(editor.controller.cornerChoiceForTesting, .custom(0))
        XCTAssertEqual(try alpha(editor.export(), 0, 0), 255)
        editor.controller.setCornersForTesting(.custom(40))
        let image = try editor.export()
        for (x, y) in [(0, 0), (1, 0), (0, 1), (1, 1)] as [(CGFloat, CGFloat)] {
            XCTAssertEqual(try alpha(image, x, y), 0)
        }
        XCTAssertEqual(try alpha(image, 0.5, 0.5), 255)
        XCTAssertEqual(try alpha(image, 0.5, 0), 255)
        XCTAssertEqual(image.size, editor.rect.size)
        editor.controller.tearDown()
    }

    func testClickedWindowFollowsItsOutlineUntilARadiusIsPicked() throws {
        let editor = try makeEditor(window: true)
        XCTAssertEqual(editor.controller.cornerChoiceForTesting, .automatic)
        XCTAssertEqual(try alpha(editor.export(), 0, 0), 0)
        XCTAssertEqual(editor.selection.cornerRadius, 30, accuracy: 3)
        editor.controller.setCornersForTesting(.custom(0))
        XCTAssertEqual(try alpha(editor.export(), 0, 0), 255, "square corners show the screen's pixels")
        editor.controller.setCornersForTesting(.automatic)
        XCTAssertEqual(try alpha(editor.export(), 0, 0), 0)
        editor.controller.tearDown()
        XCTAssertEqual(editor.selection.cornerRadius, 0)
        XCTAssertFalse(editor.selection.hidesSizeLabel)
    }

    func testChangingTheSelectionDropsTheOutlineButKeepsAPickedRadius() throws {
        let first = try makeEditor(window: true)
        first.controller.isWindowCapture = false
        XCTAssertEqual(first.controller.cornerChoiceForTesting, .custom(0))
        first.controller.tearDown()
        let second = try makeEditor(window: true)
        second.controller.setCornersForTesting(.custom(18))
        second.controller.isWindowCapture = false
        XCTAssertEqual(second.controller.cornerChoiceForTesting, .custom(18))
        second.controller.tearDown()
    }

    func testRadiusIsCappedAtHalfTheShortSide() throws {
        let editor = try makeEditor(window: false)
        editor.controller.setCornersForTesting(.custom(5000))
        XCTAssertEqual(editor.selection.cornerRadius, floor(editor.rect.height / 2))
        XCTAssertEqual(try alpha(editor.export(), 0.5, 0.5), 255)
        editor.controller.tearDown()
    }

    func testRadiusSurvivesSuspendAndRestore() throws {
        let editor = try makeEditor(window: true)
        editor.controller.setCornersForTesting(.custom(22))
        let state = try XCTUnwrap(editor.controller.restorableState())
        editor.controller.tearDown()
        let restored = try makeEditor(window: true)
        restored.controller.restoreState(state)
        XCTAssertEqual(restored.controller.cornerChoiceForTesting, .custom(22))
        restored.controller.tearDown()
    }

    func testCornersCanStillChangeAfterRotation() throws {
        let editor = try makeEditor(window: true)
        editor.controller.setCornersForTesting(.custom(0))
        editor.controller.rotateForTesting()
        XCTAssertEqual(try editor.export().size, NSSize(width: 300, height: 420))
        XCTAssertEqual(try alpha(editor.export(), 0, 0), 255)
        editor.controller.setCornersForTesting(.automatic)
        XCTAssertEqual(try alpha(editor.export(), 0, 0), 0)
        editor.controller.setCornersForTesting(.custom(60))
        XCTAssertEqual(try alpha(editor.export(), 1, 1), 0)
        XCTAssertEqual(try alpha(editor.export(), 0.5, 0), 255)
        editor.controller.tearDown()
    }

    func testLongScreenshotHidesTheControls() throws {
        let editor = try makeEditor(window: false)
        editor.controller.setCornersForTesting(.custom(30))
        XCTAssertNotNil(editor.controller.selectionInfoBarForTesting)
        editor.controller.loadLongScreenshotForTesting(NSImage(size: NSSize(width: 300, height: 900), flipped: false) {
            NSColor.white.setFill(); $0.fill(); return true
        })
        XCTAssertNil(editor.controller.selectionInfoBarForTesting)
        XCTAssertEqual(editor.selection.cornerRadius, 0)
        XCTAssertEqual(try alpha(editor.export(), 0, 0), 255)
        editor.controller.tearDown()
    }

    /// The preview must cut the same pixels as the export.
    func testPreviewMatchesExportedCorner() throws {
        let path = WindowEffects.cornerPath(in: CGRect(x: 0, y: 0, width: 200, height: 160), radius: 40)
        let image = NSImage(size: NSSize(width: 200, height: 160), flipped: false) { NSColor.white.setFill(); $0.fill(); return true }
        let cut = WindowEffects.cuttingCorners(of: image, radius: 40)
        let rep = NSBitmapImageRep(cgImage: try XCTUnwrap(cut.cgImagePreservingBacking()))
        let scale = CGFloat(rep.pixelsWide) / 200
        for x in stride(from: 1, to: 60, by: 4) {
            for y in stride(from: 1, to: 60, by: 4) {
                let point = CGPoint(x: CGFloat(x) + 0.5, y: CGFloat(y) + 0.5)
                let value = rep.colorAt(x: Int(point.x * scale), y: Int(point.y * scale))?.alphaComponent ?? 0
                if value > 0.05, value < 0.95 { continue } // antialiased rim
                XCTAssertEqual(value > 0.5, path.contains(CGPoint(x: point.x, y: 160 - point.y)), "\(point)")
            }
        }
    }

    func testRecordingShapeFollowsTheRadius() throws {
        let image = try XCTUnwrap(WindowEffects.cornerShapeImage(size: NSSize(width: 100, height: 80), radius: 20, scale: 2))
        let coverage = try XCTUnwrap(WindowShapeMask(windowImage: image)?.coverage(width: 200, height: 160))
        XCTAssertEqual(coverage[0], 0)
        XCTAssertEqual(coverage[80 * 200 + 100], 255)
        XCTAssertNil(WindowEffects.cornerShapeImage(size: NSSize(width: 100, height: 80), radius: 0, scale: 2))
    }

    // MARK: Controls

    func testPanelTogglesAndTypingANumberApplies() throws {
        let editor = try makeEditor(window: false)
        let bar = try XCTUnwrap(editor.controller.selectionInfoBarForTesting)
        XCTAssertNil(editor.controller.cornerRadiusPanelForTesting)
        bar.onToggle?()
        let panel = try XCTUnwrap(editor.controller.cornerRadiusPanelForTesting)
        XCTAssertFalse(panel.frame.intersects(bar.frame))
        XCTAssertFalse(editor.controller.isTextEditing)

        let field = try XCTUnwrap(textField(in: panel))
        XCTAssertTrue(editor.window.makeFirstResponder(field))
        XCTAssertTrue(editor.controller.isTextEditing, "shortcuts must not fire while typing a radius")
        let text = try XCTUnwrap(field.currentEditor() as? NSTextView)
        text.string = "24"
        XCTAssertTrue(panel.control(field, textView: text, doCommandBy: #selector(NSResponder.insertNewline(_:))))
        XCTAssertEqual(editor.controller.cornerChoiceForTesting, .custom(24))
        XCTAssertFalse(editor.controller.isTextEditing)

        XCTAssertTrue(editor.window.makeFirstResponder(field))
        let again = try XCTUnwrap(field.currentEditor() as? NSTextView)
        _ = panel.control(field, textView: again, doCommandBy: #selector(NSResponder.moveUp(_:)))
        XCTAssertEqual(editor.controller.cornerChoiceForTesting, .custom(25))
        _ = panel.control(field, textView: again, doCommandBy: #selector(NSResponder.moveDownAndModifySelection(_:)))
        XCTAssertEqual(editor.controller.cornerChoiceForTesting, .custom(15))

        bar.onToggle?()
        XCTAssertNil(editor.controller.cornerRadiusPanelForTesting)
        editor.controller.setCornersForTesting(.custom(0))
        bar.onApplyLast?()
        XCTAssertEqual(editor.controller.cornerChoiceForTesting, .custom(15))
        editor.controller.tearDown()
    }

    /// Toolbar buttons and double-tap ⌘ leave the focus in the number field.
    func testATypedRadiusCountsWithoutPressingReturn() throws {
        for finish in ["action", "close"] {
            let editor = try makeEditor(window: false)
            let bar = try XCTUnwrap(editor.controller.selectionInfoBarForTesting)
            bar.onToggle?()
            let panel = try XCTUnwrap(editor.controller.cornerRadiusPanelForTesting)
            let field = try XCTUnwrap(textField(in: panel))
            XCTAssertTrue(editor.window.makeFirstResponder(field))
            try XCTUnwrap(field.currentEditor()).string = "24"
            if finish == "action" { editor.controller.commitPendingInput() } else { bar.onToggle?() }
            XCTAssertEqual(editor.controller.cornerChoiceForTesting, .custom(24), finish)
            editor.controller.tearDown()
        }
    }

    func testPlacementKeepsControlsOnScreenAndApart() {
        let bounds = NSRect(x: 0, y: 0, width: 1512, height: 982)
        let barSize = NSSize(width: 190, height: 22), panelSize = NSSize(width: 400, height: 36)
        let selections = [
            NSRect(x: 300, y: 200, width: 500, height: 300),
            NSRect(x: 0, y: 0, width: 1512, height: 982),
            NSRect(x: 0, y: 63, width: 1512, height: 886),
            NSRect(x: 1400, y: 500, width: 112, height: 400),
            NSRect(x: 200, y: 10, width: 500, height: 600),
            NSRect(x: 200, y: 700, width: 300, height: 270)
        ]
        for selection in selections {
            let toolbar = EditorToolbarPlacement.primaryToolbarRect(
                referenceRect: selection, in: bounds, size: NSSize(width: 620, height: 44), topSafeInset: 32)
            let bar = CornerControlPlacement.infoBar(
                size: barSize, selection: selection, bounds: bounds, topInset: 32, avoiding: [toolbar])
            let panel = CornerControlPlacement.panel(
                size: panelSize, bar: bar, bounds: bounds, topInset: 32, avoiding: [toolbar])
            let safe = NSRect(x: 0, y: 0, width: 1512, height: 950)
            XCTAssertTrue(safe.contains(bar), "\(selection) \(bar)")
            XCTAssertTrue(safe.contains(panel), "\(selection) \(panel)")
            XCTAssertFalse(bar.intersects(toolbar), "\(selection)")
            XCTAssertFalse(panel.intersects(bar), "\(selection)")
            XCTAssertFalse(panel.intersects(toolbar), "\(selection)")
        }
    }

    /// Writes corner-*.png when `CLIP_SNAPSHOT_DIR` is set.
    func testSnapshots() throws {
        guard let dir = ProcessInfo.processInfo.environment["CLIP_SNAPSHOT_DIR"] else { throw XCTSkip("no output directory") }
        for (name, window, choice) in [
            ("region-0", false, CornerChoice.custom(0)), ("region-40", false, .custom(40)),
            ("window-auto", true, .automatic), ("window-10", true, .custom(10))
        ] {
            let editor = try makeEditor(window: window)
            editor.controller.selectionInfoBarForTesting?.onToggle?()
            editor.controller.setCornersForTesting(choice)
            // Offscreen caching skips everything behind the glass panel, so
            // each layer of the editor draws itself here, back to front.
            let view = editor.selection
            let rep = try XCTUnwrap(NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width * 2), pixelsHigh: Int(view.bounds.height * 2),
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            rep.size = view.bounds.size
            let canvas = try XCTUnwrap(editor.controller.canvasScrollViewForTesting?.documentView?.subviews
                .compactMap { $0 as? EditCanvasView }.first)
            let layers: [NSView?] = [
                view, canvas, editor.controller.selectionChromeOverlayForTesting,
                editor.controller.selectionInfoBarForTesting, editor.controller.cornerRadiusPanelForTesting
            ]
            for layer in layers.compactMap({ $0 }) {
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
                let origin = layer.convert(NSPoint.zero, to: view)
                NSGraphicsContext.current?.cgContext.translateBy(x: origin.x, y: origin.y)
                if layer is CornerRadiusPanel, let panelRep = layer.bitmapImageRepForCachingDisplay(in: layer.bounds) {
                    layer.cacheDisplay(in: layer.bounds, to: panelRep)
                    panelRep.draw(in: layer.bounds)
                } else {
                    layer.draw(layer.bounds)
                }
                NSGraphicsContext.restoreGraphicsState()
            }
            let area = editor.rect.insetBy(dx: -90, dy: -110)
            let scale = CGFloat(rep.pixelsWide) / view.bounds.width
            let crop = try XCTUnwrap(rep.cgImage?.cropping(to: CGRect(
                x: area.minX * scale, y: (view.bounds.height - area.maxY) * scale,
                width: area.width * scale, height: area.height * scale)))
            try NSBitmapImageRep(cgImage: crop).representation(using: .png, properties: [:])?
                .write(to: URL(fileURLWithPath: dir).appendingPathComponent("corner-\(name).png"))
            editor.controller.tearDown()
        }
    }

    // MARK: Fixture

    /// The glass background may wrap the panel's content one level deeper.
    private func textField(in view: NSView) -> NSTextField? {
        (view as? NSTextField) ?? view.subviews.lazy.compactMap { self.textField(in: $0) }.first
    }

    private struct Editor {
        let controller: EditWindowController
        let selection: SelectionView
        let window: NSWindow
        let rect: NSRect
        func export() throws -> NSImage { try XCTUnwrap(controller.compositeImageForTesting()) }
    }

    private func makeEditor(window isWindow: Bool) throws -> Editor {
        let screen = try XCTUnwrap(NSScreen.screens.first)
        let size = screen.frame.size
        let scale: CGFloat = 2
        let rect = NSRect(x: 300, y: 260, width: 420, height: 300)
        let snapshot = try XCTUnwrap(draw(size: size, scale: scale) { context in
            context.setFillColor(CGColor(red: 0.82, green: 0.87, blue: 0.92, alpha: 1))
            context.fill(CGRect(origin: .zero, size: size))
            context.setFillColor(CGColor(red: 0.2, green: 0.25, blue: 0.3, alpha: 1))
            for y in stride(from: 0, to: size.height, by: 26) {
                context.fill(CGRect(x: 40, y: y, width: size.width - 80, height: 8))
            }
            if isWindow {
                context.setFillColor(CGColor(red: 0.11, green: 0.11, blue: 0.13, alpha: 1))
                context.addPath(WindowEffects.cornerPath(in: rect, radius: 30))
                context.fillPath()
            }
        })
        let silhouette = isWindow ? try XCTUnwrap(draw(size: rect.size, scale: scale) { context in
            context.setFillColor(CGColor(red: 0.11, green: 0.11, blue: 0.13, alpha: 1))
            context.addPath(WindowEffects.cornerPath(in: CGRect(origin: .zero, size: rect.size), radius: 30))
            context.fillPath()
        }) : nil

        let window = NSWindow(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: true)
        window.appearance = NSAppearance(named: .aqua)
        window.isReleasedWhenClosed = false
        windows.append(window)
        let selection = SelectionView(frame: NSRect(origin: .zero, size: size))
        let host = NSView(frame: selection.frame)
        host.wantsLayer = true
        host.addSubview(selection)
        window.contentView = host
        selection.setBackgroundSnapshot(cgImage: snapshot, pointSize: size)
        selection.updateSelectionRect(rect)
        let controller = EditWindowController(
            captureRect: CGRect(x: rect.minX, y: size.height - rect.maxY, width: rect.width, height: rect.height),
            screen: screen, selectionRect: rect, selectionViewRect: rect, hostSelectionView: selection,
            preSnapshot: snapshot,
            windowBaseImage: silhouette.map { NSImage(cgImage: $0, size: rect.size) },
            isWindowCapture: isWindow,
            onRecordingSelection: { _, _, _ in }, onComplete: { _ in }
        )
        controller.show()
        window.orderOut(nil)
        return Editor(controller: controller, selection: selection, window: window, rect: rect)
    }

    private func draw(size: NSSize, scale: CGFloat, _ body: (CGContext) -> Void) -> CGImage? {
        guard let context = CGContext(
            data: nil, width: Int(size.width * scale), height: Int(size.height * scale), bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.scaleBy(x: scale, y: scale)
        body(context)
        return context.makeImage()
    }

    /// Alpha at a fractional position, 0,0 = top left.
    private func alpha(_ image: NSImage, _ x: CGFloat, _ y: CGFloat) throws -> Int {
        let rep = NSBitmapImageRep(cgImage: try XCTUnwrap(image.cgImagePreservingBacking()))
        let color = try XCTUnwrap(rep.colorAt(
            x: Int(x * CGFloat(rep.pixelsWide - 1)), y: Int(y * CGFloat(rep.pixelsHigh - 1))))
        return Int((color.alphaComponent * 255).rounded())
    }
}
