import AppKit
import QuartzCore

enum SelectionStartReason: Equatable {
    case newSelection
    case existingSelectionAdjustment
}

protocol SelectionViewDelegate: AnyObject {
    func selectionDidStart(reason: SelectionStartReason)
    func selectionDidHoverWindow(_ window: DetectedWindow?)
    /// - Parameter isWindowSelection: true when the rect came from clicking a
    ///   detected window (no drag), so the editor can apply window-only
    ///   effects like rounded corners. False for free-drag / resize / preset.
    /// - Parameter windowID: the WindowServer id for clicked-window captures.
    ///   nil for free-drag / resize / preset selections.
    func selectionDidComplete(rect: NSRect, inView view: NSView, isWindowSelection: Bool, windowID: CGWindowID?)
    func selectionDidChange(rect: NSRect, inView view: NSView)
    func selectionMaskDidDoubleClick(inView view: NSView)
    func selectionDidDoubleClickInsideSelection(inView view: NSView)
}

extension SelectionViewDelegate {
    func selectionDidHoverWindow(_ window: DetectedWindow?) {}
    func selectionDidChange(rect: NSRect, inView view: NSView) {}
    func selectionMaskDidDoubleClick(inView view: NSView) {}
    func selectionDidDoubleClickInsideSelection(inView view: NSView) {}
}

class SelectionView: NSView {
    weak var delegate: SelectionViewDelegate?
    var onFirstDrawCompleted: (() -> Void)?
    var onFirstFramePresented: (() -> Void)?
    private var firstFrameDisplayLink: CADisplayLink?
    private var didReportFirstDraw = false
    private var didScheduleFirstFramePresentation = false

    // MARK: - State

    private enum State {
        case idle
        case drawing
        case selected
    }

    private enum DragAction {
        case none
        case drawNew
        case move
        case resize(HandlePosition)
    }

    enum HandlePosition: CaseIterable {
        case topLeft, topRight, bottomLeft, bottomRight
        case topCenter, bottomCenter, leftCenter, rightCenter
    }

    private var state: State = .idle
    private var dragAction: DragAction = .none
    private var selectionOrigin: NSPoint = .zero
    private var selectionRect: NSRect?
    private var dragStart: NSPoint = .zero
    private var dragOriginalRect: NSRect = .zero

    // Whether annotation tools are active (pass mouse events through to canvas)
    var annotationToolActive = false {
        didSet { if annotationToolActive != oldValue { refreshCursorRects() } }
    }
    /// Fired right before a drag inside the selection starts moving it, so
    /// the editor can commit text and drop its annotation selection first.
    var onMoveWillBegin: (() -> Void)?

    // When true, clicking outside selection won't start a new selection
    var selectionLocked = false {
        didSet {
            if selectionLocked != oldValue {
                refreshCursorRects()
            }
        }
    }

    // Scroll capture mode: update border styling while the controller manages event routing.
    var scrollCaptureActive = false
    /// Set once a long screenshot replaces the selection's content. The
    /// frozen desktop around it shows the same page, so the result is lifted
    /// off it with a darker dim and a shadow to keep the two apart.
    var emphasizesSelection = false {
        didSet { if emphasizesSelection != oldValue { needsDisplay = true } }
    }

    // When false, the selection frame becomes a fixed viewport.
    var selectionInteractionEnabled = true {
        didSet {
            if selectionInteractionEnabled != oldValue {
                refreshCursorRects()
                needsDisplay = true
            }
        }
    }
    /// Optional bounds for moving/resizing an established selection. Image
    /// crop mode uses the original image frame so handles can reveal only
    /// pixels that actually exist, while normal screen capture continues to
    /// use the full overlay bounds.
    var selectionAdjustmentBounds: NSRect?
    var aspectRatio: CGFloat? = nil
    var selectionSizeLabelOverride: String? {
        didSet { needsDisplay = true }
    }

    /// Corner radius of the frame and the bright cutout, in view points.
    var cornerRadius: CGFloat = 0 {
        didSet { if oldValue != cornerRadius { needsDisplay = true } }
    }
    /// A clicked window's image: its transparent corners are dimmed exactly
    /// instead of by `cornerRadius`.
    var cornerSilhouette: NSImage? {
        didSet { if oldValue !== cornerSilhouette { needsDisplay = true } }
    }
    /// The editor shows the size in its own bar.
    var hidesSizeLabel = false {
        didSet { if oldValue != hidesSizeLabel { needsDisplay = true } }
    }

    /// Set by OverlayWindowController after it has claimed focus for the
    /// session. Until then pointer motion must not activate Clip.
    var mayActivateOnMouseMove = false

    // MARK: - Pre-captured Snapshot

    /// Full-screen snapshot taken before overlays appear, preserving transient menus/popups.
    var backgroundSnapshot: NSImage?
    /// Same pixels as `backgroundSnapshot`, kept for the edge loupe.
    private var backgroundCGImage: CGImage?
    private var edgeLoupe: EdgeLoupeWindow?
    private var edgeLoupeHideWork: DispatchWorkItem?

    /// Seeds the frozen desktop background from a CGImage produced by the
    /// off-main-thread pre-capture path.
    func setBackgroundSnapshot(cgImage: CGImage, pointSize: NSSize) {
        backgroundSnapshot = NSImage(cgImage: cgImage, size: pointSize)
        backgroundCGImage = cgImage
        awaitsBackgroundSnapshot = false
        needsDisplay = true
    }

    /// True while the desktop snapshot is still being taken. The overlay is
    /// already on screen by then, so anything drawn now (the hovered window's
    /// frame, the dimming) would be photographed into the snapshot and stay
    /// in the background and the exported image (2026-10-27). Draw nothing
    /// until the snapshot arrives or capture gives up.
    var awaitsBackgroundSnapshot = false {
        didSet { if oldValue != awaitsBackgroundSnapshot { needsDisplay = true } }
    }

    func cancelFirstFramePresentationTracking() {
        firstFrameDisplayLink?.invalidate()
        firstFrameDisplayLink = nil
        onFirstDrawCompleted = nil
        onFirstFramePresented = nil
    }

    // MARK: - Window Detection

    /// Set by OverlayWindowController so the view can detect windows under the cursor.
    var windowDetector: WindowDetector?

    /// The window rect currently highlighted under the cursor (view coordinates).
    /// This is clipped to the overlay's visible bounds so the hover cutout
    /// stays drawable even when the real window extends off screen.
    private var hoverWindowRect: NSRect?
    /// The full detected window rect in view coordinates. This may extend
    /// outside `bounds`; use it for the actual clicked-window capture so the
    /// output keeps the real window dimensions.
    private var hoverWindowFullRect: NSRect?
    private var hoverWindowID: CGWindowID?

    /// Pending window selection — confirmed on mouseUp if no significant drag occurs.
    private var pendingWindowRect: NSRect?
    private var pendingWindowID: CGWindowID?
    private let windowClickThreshold: CGFloat = 4

    // MARK: - Constants

    private let accentColor = Brand.accent
    private let handleHitSize: CGFloat = 12
    private let borderWidth: CGFloat = 2.0
    private let dimmingOverlayAlpha: CGFloat = 0.40

    // MARK: - Public

    var currentSelectionRect: NSRect? { selectionRect }

    /// Repaints only the area a selection or hover rect change can touch.
    /// The view spans the whole display and `draw` repaints the frozen
    /// snapshot over the dirty area, so invalidating the full bounds on every
    /// pointer event rasterises the entire backing store per frame (about
    /// 15 M pixels on a 5K display). Outside the rect only the frame, the
    /// handles, the size label and, when emphasised, the drop shadow change.
    /// A transition from no rect to a rect (or back) toggles the dimming over
    /// the whole view, so that case still repaints everything.
    private func invalidate(from oldRect: NSRect?, to newRect: NSRect?) {
        guard let oldRect, let newRect,
              oldRect.width > 0 || oldRect.height > 0,
              newRect.width > 0 || newRect.height > 0 else {
            needsDisplay = true
            return
        }
        let dirty = decoratedRect(oldRect).union(decoratedRect(newRect)).intersection(bounds)
        guard !dirty.isEmpty else { return }
        setNeedsDisplay(dirty)
    }

    private func decoratedRect(_ rect: NSRect) -> NSRect {
        let outset: CGFloat = emphasizesSelection ? 60 : 16
        let label = NSRect(x: rect.minX - 4, y: rect.maxY, width: max(rect.width, 360) + 8, height: 44)
        return rect.insetBy(dx: -outset, dy: -outset).union(label)
    }

    func refreshHoverAtCurrentMouseLocation() {
        guard state == .idle, !selectionLocked else { return }
        updateWindowHover(screenPoint: NSEvent.mouseLocation)
    }

    func updateSelectionRect(_ rect: NSRect) {
        selectionRect = rect
        state = .selected
        needsDisplay = true
        refreshCursorRects()
    }

    /// Translate the selection rect by `delta` from the supplied
    /// `originalRect` and notify the delegate. Used by the editor toolbar's
    /// drag-handle button — it captures the rect at mouseDown and forwards
    /// per-frame deltas while the user drags. Mirrors the clamping done by
    /// the in-rect `.move` gesture so the selection stays on screen.
    func moveByExternalDrag(deltaFromOriginal delta: CGSize, originalRect: NSRect) {
        var newRect = originalRect.offsetBy(dx: delta.width, dy: delta.height)
        newRect = clampedForMove(newRect)
        let previousRect = selectionRect
        selectionRect = newRect
        state = .selected
        delegate?.selectionDidChange(rect: newRect, inView: self)
        invalidate(from: previousRect, to: newRect)
    }

    /// Mirror of `mouseUp`'s `.move` finalize: notify the delegate that the
    /// selection rect's final position is committed.
    func finalizeExternalDrag() {
        if let rect = selectionRect {
            delegate?.selectionDidComplete(rect: rect, inView: self, isWindowSelection: false, windowID: nil)
        }
    }

    /// Resize the selection rect using a handle drag driven by an overlay
    /// (e.g. `SelectionChromeOverlay`) rather than the SelectionView's own
    /// mouse handling. Mirrors `mouseDragged`'s `.resize` branch.
    func resizeByExternalDrag(handle: HandlePosition, originalRect: NSRect, currentPoint: NSPoint) {
        let newRect = SelectionView.resizedRect(
            from: originalRect,
            handle: handle,
            currentPoint: currentPoint,
            aspectRatio: aspectRatio,
            bounds: selectionAdjustmentBounds ?? bounds
        )
        let previousRect = selectionRect
        selectionRect = newRect
        state = .selected
        delegate?.selectionDidChange(rect: newRect, inView: self)
        invalidate(from: previousRect, to: newRect)
        updateEdgeLoupe(handle: handle, rect: newRect, cursor: currentPoint)
    }

    /// Mirror of `mouseUp`'s `.resize` finalize.
    func finalizeExternalResize() {
        dismissEdgeLoupe()
        if let rect = selectionRect {
            delegate?.selectionDidComplete(rect: rect, inView: self, isWindowSelection: false, windowID: nil)
        }
    }

    // MARK: - Edge loupe

    /// Shows the loupe centered on the dragged edge. Corners center on the
    /// corner; side handles center on the edge at the cursor's height or
    /// width. The lens sits on the selection's inner side of the cursor.
    private func updateEdgeLoupe(handle: HandlePosition, rect: NSRect, cursor: NSPoint) {
        guard let image = backgroundCGImage, !scrollCaptureActive,
              let window, let screen = window.screen else { return }
        let side = Self.outwardDirection(of: handle)
        let anchor = Self.loupeAnchor(handle: handle, rect: rect, cursor: cursor)
        let loupe = edgeLoupe ?? EdgeLoupeWindow()
        edgeLoupe = loupe
        let cursorOnScreen = window.convertPoint(toScreen: convert(cursor, to: nil))
        loupe.update(
            image: image,
            imageBounds: bounds,
            anchor: anchor,
            selection: rect,
            placement: CGVector(dx: -side.dx, dy: -side.dy),
            cursor: cursorOnScreen,
            screenFrame: screen.frame
        )
    }

    func dismissEdgeLoupe() {
        edgeLoupeHideWork?.cancel()
        edgeLoupeHideWork = nil
        edgeLoupe?.dismiss()
    }

    // MARK: - Keyboard adjustment

    enum KeyboardAdjustment: Equatable {
        case move(CGVector)
        /// Moves the bottom-right corner; the top-left stays put.
        case resize(CGVector)
    }

    /// Arrow keys move the selection 1 pt, ⌘ + arrow moves its right or
    /// bottom edge, and ⇧ makes either step 10 pt (Shottr and ShareX use
    /// the same scheme). ⌃ and ⌥ combinations are left alone.
    static func keyboardAdjustment(for event: NSEvent) -> KeyboardAdjustment? {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard !flags.contains(.option), !flags.contains(.control) else { return nil }
        let step: CGFloat = flags.contains(.shift) ? 10 : 1
        let delta: CGVector
        switch event.keyCode {
        case 123: delta = CGVector(dx: -step, dy: 0)
        case 124: delta = CGVector(dx: step, dy: 0)
        case 125: delta = CGVector(dx: 0, dy: -step)
        case 126: delta = CGVector(dx: 0, dy: step)
        default: return nil
        }
        return flags.contains(.command) ? .resize(delta) : .move(delta)
    }

    /// Applies an arrow-key adjustment to the established selection and
    /// commits it the way a finished drag does. Resizing flashes the loupe
    /// on the moving corner so single-pixel steps can be checked.
    @discardableResult
    func adjustFromKeyboard(_ adjustment: KeyboardAdjustment) -> Bool {
        guard state == .selected, selectionInteractionEnabled, !scrollCaptureActive,
              case .none = dragAction, let rect = selectionRect else { return false }
        let newRect: NSRect
        switch adjustment {
        case .move(let d):
            newRect = clampedForMove(rect.offsetBy(dx: d.dx, dy: d.dy))
        case .resize(let d):
            newRect = SelectionView.resizedRect(
                from: rect,
                handle: .bottomRight,
                currentPoint: NSPoint(x: rect.maxX + d.dx, y: rect.minY + d.dy),
                aspectRatio: aspectRatio,
                bounds: selectionAdjustmentBounds ?? bounds
            )
        }
        guard newRect != rect else { return true }
        selectionRect = newRect
        invalidate(from: rect, to: newRect)
        refreshCursorRects()
        delegate?.selectionDidChange(rect: newRect, inView: self)
        delegate?.selectionDidComplete(rect: newRect, inView: self, isWindowSelection: false, windowID: nil)
        if case .resize = adjustment {
            updateEdgeLoupe(handle: .bottomRight, rect: newRect, cursor: NSPoint(x: newRect.maxX, y: newRect.minY))
            edgeLoupeHideWork?.cancel()
            let work = DispatchWorkItem { [weak self] in self?.dismissEdgeLoupe() }
            edgeLoupeHideWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.9, execute: work)
        }
        return true
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil { dismissEdgeLoupe() }
    }

    static func outwardDirection(of handle: HandlePosition) -> CGVector {
        switch handle {
        case .topLeft: return CGVector(dx: -1, dy: 1)
        case .topRight: return CGVector(dx: 1, dy: 1)
        case .bottomLeft: return CGVector(dx: -1, dy: -1)
        case .bottomRight: return CGVector(dx: 1, dy: -1)
        case .topCenter: return CGVector(dx: 0, dy: 1)
        case .bottomCenter: return CGVector(dx: 0, dy: -1)
        case .leftCenter: return CGVector(dx: -1, dy: 0)
        case .rightCenter: return CGVector(dx: 1, dy: 0)
        }
    }

    static func loupeAnchor(handle: HandlePosition, rect: NSRect, cursor: NSPoint) -> NSPoint {
        let side = outwardDirection(of: handle)
        let x: CGFloat = side.dx < 0 ? rect.minX : side.dx > 0 ? rect.maxX
            : max(rect.minX, min(rect.maxX, cursor.x))
        let y: CGFloat = side.dy < 0 ? rect.minY : side.dy > 0 ? rect.maxY
            : max(rect.minY, min(rect.maxY, cursor.y))
        return NSPoint(x: x, y: y)
    }

    // MARK: - Cursors

    /// Registers the initial crosshair and the selected frame's directional
    /// resize cursors. Explicit mouse-event updates below mirror these rects
    /// so drag events cannot fall back to the initial crosshair.
    /// OverlayWindowController activates Clip before invalidating cursor
    /// rects, because AppKit cursor ownership is scoped to the frontmost app.
    override func resetCursorRects() {
        super.resetCursorRects()
        if state == .idle, !selectionLocked {
            addCursorRect(bounds, cursor: .crosshair)
        } else if state == .selected,
                  selectionInteractionEnabled,
                  let rect = selectionRect {
            // Interior first, handles after, so handle cursors win at the edges.
            if !annotationToolActive {
                let inside = rect.intersection(bounds)
                if !inside.isNull { addCursorRect(inside, cursor: .openHand) }
            }
            let positions = SelectionView.handlePositions(for: rect)
            for (index, handle) in HandlePosition.allCases.enumerated() {
                let position = positions[index]
                let cursorRect = NSRect(
                    x: position.x - handleHitSize / 2,
                    y: position.y - handleHitSize / 2,
                    width: handleHitSize,
                    height: handleHitSize
                ).intersection(bounds)
                if !cursorRect.isNull {
                    addCursorRect(
                        cursorRect,
                        cursor: SelectionView.cursorForHandle(handle)
                    )
                }
            }
        }
    }

    /// Tells WindowServer to re-evaluate cursor rects for this view.
    /// Call after state changes that affect which cursor should appear.
    func refreshCursorRects() {
        window?.invalidateCursorRects(for: self)
    }

    /// Gives an editor subview a single source of truth for the outer
    /// selection frame's resize handles. Editor views can receive tracking
    /// events while the pointer is still inside the selected canvas, so they
    /// must preserve this cursor instead of replacing it with their own.
    @discardableResult
    func setResizeCursorIfNeeded(at point: NSPoint, from sourceView: NSView) -> Bool {
        guard state == .selected,
              selectionInteractionEnabled,
              let rect = selectionRect
        else { return false }

        let localPoint = convert(point, from: sourceView)
        guard let handle = hitTestHandle(point: localPoint, rect: rect) else {
            return false
        }
        SelectionView.setCursorForHandle(handle)
        return true
    }

    // MARK: - Mouse Events

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        updateCursor(at: point)
        if shouldConfirmFromSelectionDoubleClick(event: event, point: point) {
            dragAction = .none
            delegate?.selectionDidDoubleClickInsideSelection(inView: self)
            return
        }
        if shouldSuspendFromMaskDoubleClick(event: event, point: point) {
            dragAction = .none
            delegate?.selectionMaskDidDoubleClick(inView: self)
            return
        }

        guard selectionInteractionEnabled else {
            dragAction = .none
            return
        }

        // On a highlighted window: defer confirmation until mouseUp.
        // If the user drags past the threshold, fall through to free-form drawing.
        if state == .idle, let hoverRect = hoverWindowRect {
            pendingWindowRect = hoverWindowFullRect ?? hoverRect
            pendingWindowID = hoverWindowID
            hoverWindowRect = nil
            hoverWindowFullRect = nil
            hoverWindowID = nil
            selectionOrigin = point
            dragStart = point
            selectionRect = NSRect(origin: point, size: .zero)
            state = .drawing
            dragAction = .drawNew
            delegate?.selectionDidStart(reason: .newSelection)
            needsDisplay = true
            return
        }

        if let rect = selectionRect, state == .selected {
            // Check control points first
            if let handle = hitTestHandle(point: point, rect: rect) {
                dragAction = .resize(handle)
                dragStart = point
                dragOriginalRect = rect
                SelectionView.setCursorForHandle(handle)
                delegate?.selectionDidStart(reason: .existingSelectionAdjustment)
                return
            }
            // Check inside selection for move
            if rect.contains(point) {
                if annotationToolActive {
                    // Let canvas handle it
                    return
                }
                onMoveWillBegin?()
                dragAction = .move
                dragStart = point
                dragOriginalRect = rect
                NSCursor.closedHand.set()
                delegate?.selectionDidStart(reason: .existingSelectionAdjustment)
                return
            }
            // Click outside selection — if locked (editor active), ignore
            if selectionLocked {
                dragAction = .none
                return
            }
        }

        // Start drawing new selection
        selectionOrigin = point
        selectionRect = NSRect(origin: point, size: .zero)
        state = .drawing
        dragAction = .drawNew
        delegate?.selectionDidStart(reason: .newSelection)
        needsDisplay = true
    }

    private func shouldSuspendFromMaskDoubleClick(event: NSEvent, point: NSPoint) -> Bool {
        guard event.clickCount >= 2,
              state == .selected,
              selectionLocked,
              let rect = selectionRect
        else { return false }
        return !rect.contains(point)
    }

    private func shouldConfirmFromSelectionDoubleClick(event: NSEvent, point: NSPoint) -> Bool {
        guard event.clickCount >= 2,
              state == .selected,
              selectionLocked,
              selectionInteractionEnabled,
              let rect = selectionRect
        else { return false }
        return rect.contains(point)
    }

    override func mouseDragged(with event: NSEvent) {
        guard selectionInteractionEnabled else { return }
        let point = convert(event.locationInWindow, from: nil)

        switch dragAction {
        case .drawNew:
            NSCursor.crosshair.set()
            // If still within click threshold, keep the pending window rect alive
            if pendingWindowRect != nil {
                let dx = abs(point.x - dragStart.x)
                let dy = abs(point.y - dragStart.y)
                if dx < windowClickThreshold && dy < windowClickThreshold {
                    return  // no visual update yet — wait for more movement or mouseUp
                }
                // Drag exceeded threshold → discard window snap, proceed with free draw
                pendingWindowRect = nil
                pendingWindowID = nil
            }
            let previousRect = selectionRect
            selectionRect = SelectionView.dragRect(
                from: selectionOrigin,
                to: point,
                aspectRatio: aspectRatio,
                bounds: bounds
            )
            invalidate(from: previousRect, to: selectionRect)

        case .move:
            NSCursor.arrow.set()
            guard let _ = selectionRect else { return }
            let dx = point.x - dragStart.x
            let dy = point.y - dragStart.y
            var newRect = dragOriginalRect.offsetBy(dx: dx, dy: dy)
            newRect = clampedForMove(newRect)
            let previousRect = selectionRect
            selectionRect = newRect
            delegate?.selectionDidChange(rect: newRect, inView: self)
            invalidate(from: previousRect, to: newRect)

        case .resize(let handle):
            SelectionView.setCursorForHandle(handle)
            let newRect = SelectionView.resizedRect(
                from: dragOriginalRect,
                handle: handle,
                currentPoint: point,
                aspectRatio: aspectRatio,
                bounds: selectionAdjustmentBounds ?? bounds
            )
            let previousRect = selectionRect
            selectionRect = newRect
            delegate?.selectionDidChange(rect: newRect, inView: self)
            invalidate(from: previousRect, to: newRect)
            updateEdgeLoupe(handle: handle, rect: newRect, cursor: point)

        case .none:
            break
        }
    }

    private func clampedForMove(_ rect: NSRect) -> NSRect {
        let adjustmentBounds = selectionAdjustmentBounds ?? bounds
        var result = rect
        result.origin.x = max(
            adjustmentBounds.minX,
            min(adjustmentBounds.maxX - result.width, result.origin.x)
        )
        result.origin.y = max(
            adjustmentBounds.minY,
            min(adjustmentBounds.maxY - result.height, result.origin.y)
        )
        return result
    }

    override func mouseUp(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard selectionInteractionEnabled else {
            dragAction = .none
            NSCursor.arrow.set()
            return
        }
        defer {
            dragAction = .none
            refreshCursorRects()
            updateCursor(at: point)
        }

        switch dragAction {
        case .drawNew:
            // Click without drag → confirm the pending window selection
            if let windowRect = pendingWindowRect {
                let windowID = pendingWindowID
                pendingWindowRect = nil
                pendingWindowID = nil
                selectionRect = windowRect
                state = .selected
                delegate?.selectionDidComplete(rect: windowRect, inView: self, isWindowSelection: true, windowID: windowID)
                needsDisplay = true
                return
            }
            guard let rect = selectionRect, rect.width >= 5, rect.height >= 5 else {
                selectionRect = nil
                state = .idle
                needsDisplay = true
                return
            }
            state = .selected
            delegate?.selectionDidComplete(rect: rect, inView: self, isWindowSelection: false, windowID: nil)
            needsDisplay = true

        case .move, .resize:
            dismissEdgeLoupe()
            if let rect = selectionRect {
                delegate?.selectionDidComplete(rect: rect, inView: self, isWindowSelection: false, windowID: nil)
            }
            needsDisplay = true

        case .none:
            break
        }
    }

    override func mouseMoved(with event: NSEvent) {
        guard selectionInteractionEnabled else { return }
        let point = convert(event.locationInWindow, from: nil)

        // In idle state, detect windows under cursor for hover highlight
        if state == .idle && !selectionLocked {
            // Clip may lose activation over time, which causes WindowServer
            // to ignore the crosshair cursor rect registered in resetCursorRects.
            // Re-activate on mouse-move so the cursor stays crosshair, but only
            // once the controller has taken focus itself: activating earlier
            // closes other apps' popovers before the frozen snapshot is taken
            // (the delay the controller waits for, 2026-11-04).
            if !NSApp.isActive, mayActivateOnMouseMove {
                NSApp.activate(ignoringOtherApps: true)
            }
            NSCursor.crosshair.set()
            updateWindowHover(with: event)
        } else {
            updateCursor(at: point)
        }
    }

    override func mouseEntered(with event: NSEvent) {
        guard selectionInteractionEnabled else { return }
        updateCursor(at: convert(event.locationInWindow, from: nil))
    }

    private func updateCursor(at point: NSPoint) {
        guard selectionInteractionEnabled else {
            NSCursor.arrow.set()
            return
        }

        if setResizeCursorIfNeeded(at: point, from: self) {
            return
        }
        if state == .idle, !selectionLocked {
            NSCursor.crosshair.set()
        } else if state == .drawing {
            NSCursor.crosshair.set()
        } else {
            NSCursor.arrow.set()
        }
    }

    // MARK: - Window Hover

    private func updateWindowHover(with event: NSEvent) {
        guard let win = self.window else {
            clearHover()
            return
        }

        // Convert view point → screen point
        let viewPoint = convert(event.locationInWindow, from: nil)
        let windowPoint = convert(viewPoint, to: nil)
        let screenPoint = win.convertPoint(toScreen: windowPoint)
        updateWindowHover(screenPoint: screenPoint)
    }

    private func updateWindowHover(screenPoint: NSPoint) {
        guard let detector = windowDetector,
              let win = self.window,
              let screen = win.screen else {
            clearHover()
            return
        }

        // Convert screen point → CG point
        let primaryHeight = NSScreen.screens[0].frame.height
        let cgPoint = CGPoint(x: screenPoint.x, y: primaryHeight - screenPoint.y)

        if let detected = detector.windowAt(cgPoint: cgPoint) {
            // Convert CG window frame → AppKit screen coords → view coords
            let appKitY = primaryHeight - detected.frame.origin.y - detected.frame.height
            let viewRect = NSRect(
                x: detected.frame.origin.x - screen.frame.origin.x,
                y: appKitY - screen.frame.origin.y,
                width: detected.frame.width,
                height: detected.frame.height
            )
            // Clamp to view bounds
            let clamped = viewRect.intersection(bounds)
            guard !clamped.isNull, clamped.width > 1, clamped.height > 1 else {
                clearHover()
                return
            }
            if hoverWindowRect != clamped
                || hoverWindowFullRect != viewRect
                || hoverWindowID != detected.windowID {
                let previousRect = hoverWindowRect
                hoverWindowRect = clamped
                hoverWindowFullRect = viewRect
                hoverWindowID = detected.windowID
                delegate?.selectionDidHoverWindow(detected)
                invalidate(from: previousRect, to: clamped)
            }
        } else {
            clearHover()
        }
    }

    private func clearHover() {
        if hoverWindowRect != nil {
            hoverWindowRect = nil
            hoverWindowFullRect = nil
            hoverWindowID = nil
            delegate?.selectionDidHoverWindow(nil)
            needsDisplay = true
        }
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        defer {
            reportFirstDrawIfNeeded()
            scheduleFirstFramePresentationIfNeeded()
        }

        if awaitsBackgroundSnapshot && backgroundSnapshot == nil { return }

        // Draw pre-captured screen snapshot as background so transient
        // menus/popups remain visible even after they dismiss.
        // Skip during scroll capture so live scrolling content shows through.
        if let snapshot = backgroundSnapshot, !scrollCaptureActive {
            snapshot.draw(in: bounds)
        }

        // Hover highlight for window detection (idle state, before any click)
        if state == .idle, let hoverRect = hoverWindowRect {
            // Dark overlay with cutout (even-odd fill preserves snapshot underneath)
            let path = CGMutablePath()
            path.addRect(bounds)
            path.addRect(hoverRect)
            context.setFillColor(NSColor.black.withAlphaComponent(dimmingOverlayAlpha).cgColor)
            context.addPath(path)
            context.fillPath(using: .evenOdd)
            // Solid accent border
            SelectionView.drawFrame(context: context, rect: hoverRect, color: accentColor)
            // Size label
            SelectionView.drawSizeLabel(context: context, rect: hoverRect)
            return
        }

        // In idle state with no selection, just show the snapshot (already drawn above)
        guard let rect = selectionRect, (state == .drawing || state == .selected),
              rect.width > 0 || rect.height > 0 else {
            return
        }

        // Dark overlay with cutout (even-odd fill preserves snapshot underneath).
        // During scroll capture, enlarge the cutout by 0.5pt so anti-aliasing
        // at the cutout edge falls outside the captured rect instead of
        // darkening its first pixel — otherwise every frame's bottom edge
        // leaves a gray line at each stitch seam.
        let path = CGMutablePath()
        path.addRect(bounds)
        let cutoutRect = scrollCaptureActive ? rect.insetBy(dx: -0.5, dy: -0.5) : rect
        path.addPath(WindowEffects.cornerPath(
            in: cutoutRect,
            radius: scrollCaptureActive || cornerSilhouette != nil ? 0 : cornerRadius
        ))
        context.setFillColor(NSColor.black.withAlphaComponent(emphasizesSelection ? 0.62 : dimmingOverlayAlpha).cgColor)
        context.addPath(path)
        context.fillPath(using: .evenOdd)

        if let cornerSilhouette, !scrollCaptureActive {
            dimCorners(outside: cornerSilhouette, in: rect, context: context)
        }

        if emphasizesSelection {
            // The fill sits under the canvas; only its shadow shows.
            context.saveGState()
            context.setShadow(offset: CGSize(width: 0, height: -10), blur: 36,
                              color: NSColor.black.withAlphaComponent(0.55).cgColor)
            context.setFillColor(NSColor.black.cgColor)
            context.fill(rect)
            context.restoreGState()
        }

        // Border: solid red during scroll capture, dashed otherwise
        if scrollCaptureActive {
            // ScreenCaptureKit sees the overlay panel, so any stroke pixels
            // inside `rect` bleed into every captured frame and produce thin
            // red lines at the left/right edges and at each stitch seam.
            // Inset enough that the stroke (and its anti-aliased fringe) sits
            // entirely outside the captured rect.
            let strokeWidth: CGFloat = borderWidth + 1
            let outerInset = -(strokeWidth / 2 + 1)
            context.setStrokeColor(Brand.alert.cgColor)
            context.setLineWidth(strokeWidth)
            context.stroke(rect.insetBy(dx: outerInset, dy: outerInset))
        } else {
            SelectionView.drawFrame(context: context, rect: rect, color: accentColor, cornerRadius: cornerRadius)
        }

        if state == .selected && selectionInteractionEnabled {
            SelectionView.drawHandles(context: context, rect: rect, color: accentColor)
            if !hidesSizeLabel {
                SelectionView.drawSizeLabel(context: context, rect: rect, origin: topLeftOrigin(of: rect))
            }
        } else if state == .selected, !hidesSizeLabel, let selectionSizeLabelOverride {
            SelectionView.drawSizeLabel(context: context, rect: rect, text: selectionSizeLabelOverride)
        }
    }

    /// Only the corner areas are touched, so the window's own translucent
    /// parts stay as they are.
    private func dimCorners(outside silhouette: NSImage, in rect: NSRect, context: CGContext) {
        let side = min(120, rect.width / 2, rect.height / 2)
        context.saveGState()
        context.clip(to: [
            CGRect(x: rect.minX, y: rect.minY, width: side, height: side),
            CGRect(x: rect.maxX - side, y: rect.minY, width: side, height: side),
            CGRect(x: rect.minX, y: rect.maxY - side, width: side, height: side),
            CGRect(x: rect.maxX - side, y: rect.maxY - side, width: side, height: side)
        ])
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        context.setFillColor(NSColor.black.withAlphaComponent(dimmingOverlayAlpha).cgColor)
        context.fill(rect)
        silhouette.draw(in: rect, from: .zero, operation: .destinationOut, fraction: 1)
        context.endTransparencyLayer()
        context.restoreGState()
    }

    private func reportFirstDrawIfNeeded() {
        guard !didReportFirstDraw else { return }
        didReportFirstDraw = true
        onFirstDrawCompleted?()
        onFirstDrawCompleted = nil
    }

    private func scheduleFirstFramePresentationIfNeeded() {
        guard !didScheduleFirstFramePresentation else { return }
        didScheduleFirstFramePresentation = true

        // draw(_:) only proves AppKit prepared the backing store. Waiting for
        // the next display refresh also captures the render-to-display gap.
        let displayLink = displayLink(
            target: self,
            selector: #selector(firstFrameDisplayLinkDidFire(_:))
        )
        firstFrameDisplayLink = displayLink
        displayLink.add(to: .main, forMode: .common)
    }

    @objc private func firstFrameDisplayLinkDidFire(_ displayLink: CADisplayLink) {
        displayLink.invalidate()
        firstFrameDisplayLink = nil
        onFirstFramePresented?()
        onFirstFramePresented = nil
    }

    /// Top-left corner of `rect` measured from the top-left of this view, the
    /// way a user reads screen coordinates.
    private func topLeftOrigin(of rect: NSRect) -> NSPoint {
        NSPoint(x: rect.minX, y: bounds.maxY - rect.maxY)
    }

    /// Dashed hairline drawn just outside the captured rect so no stroke
    /// pixel bleeds into the image: a white base line with accent dashes on
    /// top, so the frame reads on any content without looking heavy.
    static func drawFrame(context: CGContext, rect: NSRect, color: NSColor, cornerRadius: CGFloat = 0) {
        let w = Brand.selectionStroke
        let path = WindowEffects.cornerPath(
            in: rect.insetBy(dx: -w / 2, dy: -w / 2), radius: cornerRadius > 0 ? cornerRadius + w / 2 : 0
        )
        context.saveGState()
        context.setLineWidth(w)
        context.setStrokeColor(NSColor.white.withAlphaComponent(0.9).cgColor)
        context.addPath(path)
        context.strokePath()
        context.setStrokeColor(color.cgColor)
        context.setLineDash(phase: 0, lengths: Brand.selectionDash)
        context.addPath(path)
        context.strokePath()
        context.restoreGState()
    }

    /// Eight round handles: white disc with an accent ring, legible on any
    /// content.
    static func drawHandles(context: CGContext, rect: NSRect, color: NSColor) {
        let d = Brand.handleDiameter
        let ring = Brand.handleRing
        for pos in handlePositions(for: rect) {
            let disc = NSRect(x: pos.x - d / 2, y: pos.y - d / 2, width: d, height: d)
            context.setFillColor(NSColor.white.cgColor)
            context.fillEllipse(in: disc)
            context.setStrokeColor(color.cgColor)
            context.setLineWidth(ring)
            context.strokeEllipse(in: disc.insetBy(dx: ring / 2, dy: ring / 2))
        }
    }

    static func sizeLabel(rect: NSRect, text: String? = nil, origin: NSPoint? = nil) -> NSAttributedString {
        let size = text ?? "\(Int(rect.width)) × \(Int(rect.height))"
        // System font with tabular digits: the numbers stop jittering while
        // the selection is dragged, and "×" matches system typography.
        let font = Brand.monoDigits(11, weight: .medium)
        let highContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        var parts: [(String, NSColor)] = []
        if let origin {
            parts.append(("\(Int(origin.x)), \(Int(origin.y))", Brand.onLabel.withAlphaComponent(highContrast ? 0.85 : 0.62)))
        }
        parts.append((size, Brand.onLabel))
        let attributed = NSMutableAttributedString()
        for (index, part) in parts.enumerated() {
            if index > 0 { attributed.append(NSAttributedString(string: "  ", attributes: [.font: font])) }
            attributed.append(NSAttributedString(string: part.0, attributes: [.font: font, .foregroundColor: part.1]))
        }
        return attributed
    }

    static func drawSizeLabel(context: CGContext, rect: NSRect, text: String? = nil, origin: NSPoint? = nil) {
        let attributed = sizeLabel(rect: rect, text: text, origin: origin)
        let highContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let textSize = attributed.size()
        let padX: CGFloat = 8, padY: CGFloat = 3
        let labelRect = NSRect(
            x: rect.origin.x,
            y: rect.maxY + 6,
            width: ceil(textSize.width) + padX * 2,
            height: ceil(textSize.height) + padY * 2
        )
        context.setFillColor((highContrast ? Brand.labelBackgroundHighContrast : Brand.labelBackground).cgColor)
        let bgPath = CGPath(roundedRect: labelRect, cornerWidth: labelRect.height / 2, cornerHeight: labelRect.height / 2, transform: nil)
        context.addPath(bgPath)
        context.fillPath()
        // Hairline rim so the dark chip still separates from dark content.
        let rimRect = labelRect.insetBy(dx: 0.5, dy: 0.5)
        context.addPath(CGPath(roundedRect: rimRect, cornerWidth: rimRect.height / 2, cornerHeight: rimRect.height / 2, transform: nil))
        context.setStrokeColor(Brand.onLabel.withAlphaComponent(highContrast ? 0.4 : 0.16).cgColor)
        context.setLineWidth(Brand.hairline)
        context.strokePath()
        attributed.draw(at: NSPoint(x: labelRect.origin.x + padX, y: labelRect.origin.y + padY))
    }

    // MARK: - Handle Positions

    static func handlePositions(for rect: NSRect) -> [NSPoint] {
        let minX = rect.minX, midX = rect.midX, maxX = rect.maxX
        let minY = rect.minY, midY = rect.midY, maxY = rect.maxY
        return [
            NSPoint(x: minX, y: maxY),  // topLeft
            NSPoint(x: maxX, y: maxY),  // topRight
            NSPoint(x: minX, y: minY),  // bottomLeft
            NSPoint(x: maxX, y: minY),  // bottomRight
            NSPoint(x: midX, y: maxY),  // topCenter
            NSPoint(x: midX, y: minY),  // bottomCenter
            NSPoint(x: minX, y: midY),  // leftCenter
            NSPoint(x: maxX, y: midY),  // rightCenter
        ]
    }

    static func hitTestHandle(point: NSPoint, rect: NSRect, hitSize: CGFloat) -> HandlePosition? {
        let positions = handlePositions(for: rect)
        let handles = HandlePosition.allCases
        for (i, pos) in positions.enumerated() {
            let hitRect = NSRect(
                x: pos.x - hitSize / 2,
                y: pos.y - hitSize / 2,
                width: hitSize,
                height: hitSize
            )
            if hitRect.contains(point) {
                return handles[i]
            }
        }
        return nil
    }

    private func hitTestHandle(point: NSPoint, rect: NSRect) -> HandlePosition? {
        SelectionView.hitTestHandle(point: point, rect: rect, hitSize: handleHitSize)
    }

    // MARK: - Resize Logic

    private static func dragRect(from origin: NSPoint, to point: NSPoint, aspectRatio: CGFloat?, bounds: NSRect) -> NSRect {
        guard let ratio = normalizedAspectRatio(aspectRatio) else {
            let x = min(origin.x, point.x)
            let y = min(origin.y, point.y)
            let width = abs(point.x - origin.x)
            let height = abs(point.y - origin.y)
            return NSRect(x: x, y: y, width: width, height: height)
        }

        let dx = point.x - origin.x
        let dy = point.y - origin.y
        let unconstrainedWidth = abs(dx)
        let unconstrainedHeight = abs(dy)
        let constrainedWidth = max(unconstrainedWidth, unconstrainedHeight * ratio)
        let constrainedHeight = constrainedWidth / ratio
        let maxWidth = dx < 0 ? origin.x - bounds.minX : bounds.maxX - origin.x
        let maxHeight = dy < 0 ? origin.y - bounds.minY : bounds.maxY - origin.y
        let size = fittedAspectSize(
            CGSize(width: constrainedWidth, height: constrainedHeight),
            aspectRatio: ratio,
            maximumWidth: maxWidth,
            maximumHeight: maxHeight
        )
        let signedWidth = dx < 0 ? -size.width : size.width
        let signedHeight = dy < 0 ? -size.height : size.height
        let maxX = origin.x + signedWidth
        let maxY = origin.y + signedHeight

        return NSRect(
            x: min(origin.x, maxX),
            y: min(origin.y, maxY),
            width: abs(signedWidth),
            height: abs(signedHeight)
        )
    }

    static func resizedRect(
        from original: NSRect,
        handle: HandlePosition,
        currentPoint: NSPoint,
        aspectRatio: CGFloat? = nil,
        bounds: NSRect
    ) -> NSRect {
        let minimumSize: CGFloat = 5
        let boundedPoint = NSPoint(
            x: max(bounds.minX, min(bounds.maxX, currentPoint.x)),
            y: max(bounds.minY, min(bounds.maxY, currentPoint.y))
        )
        var minX = original.minX
        var minY = original.minY
        var maxX = original.maxX
        var maxY = original.maxY

        switch handle {
        case .topLeft:
            minX = min(boundedPoint.x, maxX - minimumSize)
            maxY = max(boundedPoint.y, minY + minimumSize)
        case .topRight:
            maxX = max(boundedPoint.x, minX + minimumSize)
            maxY = max(boundedPoint.y, minY + minimumSize)
        case .bottomLeft:
            minX = min(boundedPoint.x, maxX - minimumSize)
            minY = min(boundedPoint.y, maxY - minimumSize)
        case .bottomRight:
            maxX = max(boundedPoint.x, minX + minimumSize)
            minY = min(boundedPoint.y, maxY - minimumSize)
        case .topCenter:
            maxY = max(boundedPoint.y, minY + minimumSize)
        case .bottomCenter:
            minY = min(boundedPoint.y, maxY - minimumSize)
        case .leftCenter:
            minX = min(boundedPoint.x, maxX - minimumSize)
        case .rightCenter:
            maxX = max(boundedPoint.x, minX + minimumSize)
        }

        let unconstrained = NSRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        guard let ratio = normalizedAspectRatio(aspectRatio) else { return unconstrained }
        return aspectLockedRect(
            from: unconstrained,
            original: original,
            handle: handle,
            aspectRatio: ratio,
            minimumSize: minimumSize,
            bounds: bounds
        )
    }

    private static func normalizedAspectRatio(_ aspectRatio: CGFloat?) -> CGFloat? {
        guard let aspectRatio, aspectRatio > 0, aspectRatio.isFinite else { return nil }
        return aspectRatio
    }

    private static func aspectLockedRect(
        from unconstrained: NSRect,
        original: NSRect,
        handle: HandlePosition,
        aspectRatio: CGFloat,
        minimumSize: CGFloat,
        bounds: NSRect
    ) -> NSRect {
        switch handle {
        case .topLeft:
            let size = fittedAspectSize(
                aspectSize(
                    fittingWidth: unconstrained.width,
                    height: unconstrained.height,
                    aspectRatio: aspectRatio,
                    minimumSize: minimumSize
                ),
                aspectRatio: aspectRatio,
                maximumWidth: original.maxX - bounds.minX,
                maximumHeight: bounds.maxY - original.minY
            )
            return NSRect(x: original.maxX - size.width, y: original.minY, width: size.width, height: size.height)
        case .topRight:
            let size = fittedAspectSize(
                aspectSize(
                    fittingWidth: unconstrained.width,
                    height: unconstrained.height,
                    aspectRatio: aspectRatio,
                    minimumSize: minimumSize
                ),
                aspectRatio: aspectRatio,
                maximumWidth: bounds.maxX - original.minX,
                maximumHeight: bounds.maxY - original.minY
            )
            return NSRect(x: original.minX, y: original.minY, width: size.width, height: size.height)
        case .bottomLeft:
            let size = fittedAspectSize(
                aspectSize(
                    fittingWidth: unconstrained.width,
                    height: unconstrained.height,
                    aspectRatio: aspectRatio,
                    minimumSize: minimumSize
                ),
                aspectRatio: aspectRatio,
                maximumWidth: original.maxX - bounds.minX,
                maximumHeight: original.maxY - bounds.minY
            )
            return NSRect(x: original.maxX - size.width, y: original.maxY - size.height, width: size.width, height: size.height)
        case .bottomRight:
            let size = fittedAspectSize(
                aspectSize(
                    fittingWidth: unconstrained.width,
                    height: unconstrained.height,
                    aspectRatio: aspectRatio,
                    minimumSize: minimumSize
                ),
                aspectRatio: aspectRatio,
                maximumWidth: bounds.maxX - original.minX,
                maximumHeight: original.maxY - bounds.minY
            )
            return NSRect(x: original.minX, y: original.maxY - size.height, width: size.width, height: size.height)
        case .topCenter:
            let size = fittedAspectSize(
                aspectSize(
                    fromHeight: unconstrained.height,
                    aspectRatio: aspectRatio,
                    minimumSize: minimumSize
                ),
                aspectRatio: aspectRatio,
                maximumWidth: symmetricMaximumLength(around: original.midX, lowerBound: bounds.minX, upperBound: bounds.maxX),
                maximumHeight: bounds.maxY - original.minY
            )
            return NSRect(x: original.midX - size.width / 2, y: original.minY, width: size.width, height: size.height)
        case .bottomCenter:
            let size = fittedAspectSize(
                aspectSize(
                    fromHeight: unconstrained.height,
                    aspectRatio: aspectRatio,
                    minimumSize: minimumSize
                ),
                aspectRatio: aspectRatio,
                maximumWidth: symmetricMaximumLength(around: original.midX, lowerBound: bounds.minX, upperBound: bounds.maxX),
                maximumHeight: original.maxY - bounds.minY
            )
            return NSRect(x: original.midX - size.width / 2, y: original.maxY - size.height, width: size.width, height: size.height)
        case .leftCenter:
            let size = fittedAspectSize(
                aspectSize(
                    fromWidth: unconstrained.width,
                    aspectRatio: aspectRatio,
                    minimumSize: minimumSize
                ),
                aspectRatio: aspectRatio,
                maximumWidth: original.maxX - bounds.minX,
                maximumHeight: symmetricMaximumLength(around: original.midY, lowerBound: bounds.minY, upperBound: bounds.maxY)
            )
            return NSRect(x: original.maxX - size.width, y: original.midY - size.height / 2, width: size.width, height: size.height)
        case .rightCenter:
            let size = fittedAspectSize(
                aspectSize(
                    fromWidth: unconstrained.width,
                    aspectRatio: aspectRatio,
                    minimumSize: minimumSize
                ),
                aspectRatio: aspectRatio,
                maximumWidth: bounds.maxX - original.minX,
                maximumHeight: symmetricMaximumLength(around: original.midY, lowerBound: bounds.minY, upperBound: bounds.maxY)
            )
            return NSRect(x: original.minX, y: original.midY - size.height / 2, width: size.width, height: size.height)
        }
    }

    private static func fittedAspectSize(
        _ size: CGSize,
        aspectRatio: CGFloat,
        maximumWidth: CGFloat,
        maximumHeight: CGFloat
    ) -> CGSize {
        let width = min(size.width, max(0, maximumWidth), max(0, maximumHeight) * aspectRatio)
        return CGSize(width: width, height: width / aspectRatio)
    }

    private static func symmetricMaximumLength(around center: CGFloat, lowerBound: CGFloat, upperBound: CGFloat) -> CGFloat {
        2 * max(0, min(center - lowerBound, upperBound - center))
    }

    private static func aspectSize(
        fittingWidth width: CGFloat,
        height: CGFloat,
        aspectRatio: CGFloat,
        minimumSize: CGFloat
    ) -> CGSize {
        var constrainedWidth = max(width, height * aspectRatio, minimumSize)
        var constrainedHeight = constrainedWidth / aspectRatio
        if constrainedHeight < minimumSize {
            constrainedHeight = minimumSize
            constrainedWidth = constrainedHeight * aspectRatio
        }
        return CGSize(width: constrainedWidth, height: constrainedHeight)
    }

    private static func aspectSize(
        fromHeight height: CGFloat,
        aspectRatio: CGFloat,
        minimumSize: CGFloat
    ) -> CGSize {
        var constrainedHeight = max(height, minimumSize)
        var constrainedWidth = constrainedHeight * aspectRatio
        if constrainedWidth < minimumSize {
            constrainedWidth = minimumSize
            constrainedHeight = constrainedWidth / aspectRatio
        }
        return CGSize(width: constrainedWidth, height: constrainedHeight)
    }

    private static func aspectSize(
        fromWidth width: CGFloat,
        aspectRatio: CGFloat,
        minimumSize: CGFloat
    ) -> CGSize {
        var constrainedWidth = max(width, minimumSize)
        var constrainedHeight = constrainedWidth / aspectRatio
        if constrainedHeight < minimumSize {
            constrainedHeight = minimumSize
            constrainedWidth = constrainedHeight * aspectRatio
        }
        return CGSize(width: constrainedWidth, height: constrainedHeight)
    }

    // MARK: - Cursor

    static func cursorForHandle(_ handle: HandlePosition) -> NSCursor {
        switch handle {
        case .topLeft:
            return ResizeHandleCursor.frameResizeCursor(for: .topLeft)
        case .topRight:
            return ResizeHandleCursor.frameResizeCursor(for: .topRight)
        case .bottomLeft:
            return ResizeHandleCursor.frameResizeCursor(for: .bottomLeft)
        case .bottomRight:
            return ResizeHandleCursor.frameResizeCursor(for: .bottomRight)
        case .topCenter:
            return ResizeHandleCursor.frameResizeCursor(for: .top)
        case .bottomCenter:
            return ResizeHandleCursor.frameResizeCursor(for: .bottom)
        case .leftCenter:
            return ResizeHandleCursor.frameResizeCursor(for: .left)
        case .rightCenter:
            return ResizeHandleCursor.frameResizeCursor(for: .right)
        }
    }

    static func setCursorForHandle(_ handle: HandlePosition) {
        cursorForHandle(handle).set()
    }

    // MARK: - Configuration

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas {
            removeTrackingArea(area)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .activeAlways, .mouseEnteredAndExited],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
    }
}
