import AppKit

class ToastWindow: NSPanel {
    private static var current: ToastWindow?
    /// Pending auto-dismissal of `current`; cancelled when a new toast
    /// replaces it so the old panel is released at once instead of living
    /// for the whole duration (callers pass up to 600 s).
    private static var dismissal: DispatchWorkItem?

    /// Off the main thread this returns the last value the main thread saw.
    /// It used to `main.sync`, which deadlocked long screenshots: the capture
    /// queue waited for main while main waited for the capture queue
    /// (2026-10-27).
    static var captureExcludedWindowNumbers: [CGWindowID] {
        if Thread.isMainThread {
            let numbers = captureExcludedWindowNumbersOnMain()
            cacheLock.withLock { cachedExcludedNumbers = numbers }
            return numbers
        }
        return cacheLock.withLock { cachedExcludedNumbers }
    }
    private static let cacheLock = NSLock()
    private static var cachedExcludedNumbers: [CGWindowID] = []
    private static func refreshExcludedCache() {
        _ = captureExcludedWindowNumbers
    }

    /// Shows a transient toast. When `topAnchor` is set (a point in screen
    /// coordinates), the toast hangs just below that point with its horizontal
    /// center aligned to it — used to pin the hint to the top-center of a
    /// selection. When `centerAnchor` is set, the toast is centered on that
    /// point — used to place the hint in the middle of a selection. Otherwise
    /// the toast is centered on `screen`.
    static func show(
        message: String = L10n.copiedToClipboard,
        on screen: NSScreen? = nil,
        topAnchor: NSPoint? = nil,
        centerAnchor: NSPoint? = nil,
        duration: TimeInterval = 1.5
    ) {
        current?.orderOut(nil)
        dismissal?.cancel()

        let toast = ToastWindow(message: message)
        current = toast

        if let anchor = topAnchor {
            let x = anchor.x - toast.frame.width / 2
            let y = anchor.y - toast.frame.height - 12
            toast.setFrameOrigin(NSPoint(x: x, y: y))
        } else if let anchor = centerAnchor {
            let x = anchor.x - toast.frame.width / 2
            let y = anchor.y - toast.frame.height / 2
            toast.setFrameOrigin(NSPoint(x: x, y: y))
        } else if let screen = screen ?? NSScreen.main {
            let x = screen.frame.midX - toast.frame.width / 2
            let y = screen.frame.midY - toast.frame.height / 2
            toast.setFrameOrigin(NSPoint(x: x, y: y))
        }

        toast.alphaValue = 0
        toast.orderFrontRegardless()
        refreshExcludedCache()
        // Status that only appears on screen must also reach VoiceOver
        // (HIG: Accessibility, VoiceOver announcements).
        NSAccessibility.post(
            element: NSApp as Any,
            notification: .announcementRequested,
            userInfo: [
                .announcement: message,
                .priority: NSAccessibilityPriorityLevel.high.rawValue,
            ]
        )

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.2
            toast.animator().alphaValue = 1.0
        }

        let work = DispatchWorkItem { [weak toast] in
            guard let toast else { return }
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.3
                toast.animator().alphaValue = 0.0
            }, completionHandler: {
                toast.orderOut(nil)
                if current === toast { current = nil }
                refreshExcludedCache()
            })
        }
        dismissal = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }

    /// Immediately hides any visible toast. Safe to call when none is showing.
    static func dismiss() {
        _ = dismissForCaptureIfNeeded()
    }

    @discardableResult
    static func dismissForCaptureIfNeeded() -> Bool {
        if Thread.isMainThread {
            return dismissForCaptureIfNeededOnMain()
        }
        // Never wait on main from another thread: main may be waiting on us.
        let visible = !cacheLock.withLock { cachedExcludedNumbers }.isEmpty
        DispatchQueue.main.async { _ = dismissForCaptureIfNeededOnMain() }
        return visible
    }

    private static func captureExcludedWindowNumbersOnMain() -> [CGWindowID] {
        let star = StarPromptPanel.visibleWindowNumber.map { [$0] } ?? []
        guard let window = current, window.isVisible else { return star }
        let windowNumber = window.windowNumber
        guard windowNumber > 0 else { return star }
        return [CGWindowID(windowNumber)] + star
    }

    private static func dismissForCaptureIfNeededOnMain() -> Bool {
        dismissal?.cancel()
        dismissal = nil
        guard let window = current, window.isVisible else {
            current = nil
            return false
        }
        window.orderOut(nil)
        current = nil
        return true
    }

    private init(message: String) {
        // Measure text to size the chip
        let textSize = message.size(withAttributes: [.font: ToastContentView.font])
        let size = NSSize(width: ceil(textSize.width) + 32, height: 32)

        super.init(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        level = .screenSaver + 3
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        ignoresMouseEvents = true
        sharingType = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let toastView = ToastContentView(frame: NSRect(origin: .zero, size: size), message: message)
        // Same chip family as the tooltip: a glass capsule, or the opaque
        // plate when Reduce Transparency is on.
        contentView = CaptureChrome.chipContentView(content: toastView, cornerRadius: size.height / 2)
    }
}

private class ToastContentView: NSView {
    /// System text with tabular digits, so counts and sizes in a message
    /// (e.g. "760 × 3526") still line up.
    static let font = Brand.monoDigits(Brand.chipFontSize + 1, weight: .medium)
    private let message: String

    init(frame: NSRect, message: String) {
        self.message = message
        super.init(frame: frame)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func draw(_ dirtyRect: NSRect) {
        CaptureChrome.drawChipPlateIfNeeded(for: self, cornerRadius: bounds.height / 2)

        let attrs: [NSAttributedString.Key: Any] = [
            .foregroundColor: NSColor.labelColor,
            .font: Self.font
        ]
        let size = message.size(withAttributes: attrs)
        let textRect = NSRect(
            x: (bounds.width - size.width) / 2,
            y: (bounds.height - size.height) / 2,
            width: size.width,
            height: size.height
        )
        message.draw(in: textRect, withAttributes: attrs)
    }
}
