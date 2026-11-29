import AppKit

/// Asks once, after the user has finished `threshold` screenshots, whether
/// they would star Clip on GitHub. A banner in the top-right corner that never
/// takes focus, so it cannot swallow a paste; whatever the user does with it,
/// it never comes back.
final class StarPromptPanel: NSPanel {
    static let threshold = 30
    private static let repoURL = URL(string: "https://github.com/chengffei/clip")!
    private static var current: StarPromptPanel?
    private static var dismissal: DispatchWorkItem?

    /// Call on every finished screenshot (copy, save, pin, AI).
    static func noteFinishedCapture() {
        DispatchQueue.main.async {
            guard !Defaults.starPromptShown else { return }
            Defaults.finishedCaptureCount += 1
            guard Defaults.finishedCaptureCount >= threshold else { return }
            Defaults.starPromptShown = true
            // Let the overlay and the copied-toast clear first.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { show() }
        }
    }

    /// Kept out of screenshots, like toasts.
    static var visibleWindowNumber: CGWindowID? {
        guard let panel = current, panel.isVisible, panel.windowNumber > 0 else { return nil }
        return CGWindowID(panel.windowNumber)
    }

    static func show() {
        current?.orderOut(nil)
        let panel = StarPromptPanel()
        current = panel
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        if let visible = screen?.visibleFrame {
            panel.setFrameOrigin(NSPoint(x: visible.maxX - panel.frame.width - 16,
                                         y: visible.maxY - panel.frame.height - 12))
        }
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { $0.duration = 0.2; panel.animator().alphaValue = 1 }
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
            .announcement: L10n.starPromptTitle(threshold),
            .priority: NSAccessibilityPriorityLevel.medium.rawValue,
        ])
        // Leaves on its own if ignored.
        let work = DispatchWorkItem { close() }
        dismissal = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 30, execute: work)
    }

    static func close() {
        dismissal?.cancel()
        dismissal = nil
        guard let panel = current else { return }
        current = nil
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.25; panel.animator().alphaValue = 0 },
                                             completionHandler: { panel.orderOut(nil) })
    }

    init() {
        let width: CGFloat = 360
        super.init(contentRect: NSRect(x: 0, y: 0, width: width, height: 120),
                   styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        level = .statusBar
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        sharingType = .none
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let glass = GlassChromeView(cornerRadius: 16)

        let icon = NSImageView(image: NSApp.applicationIconImage)
        icon.imageScaling = .scaleProportionallyUpOrDown

        let title = NSTextField(wrappingLabelWithString: L10n.starPromptTitle(Self.threshold))
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        title.textColor = .labelColor

        let message = NSTextField(wrappingLabelWithString: L10n.starPromptMessage)
        message.font = .systemFont(ofSize: 12)
        message.textColor = .secondaryLabelColor

        let later = NSButton(title: L10n.starPromptDismiss, target: Self.self, action: #selector(Self.dismissTapped))
        later.controlSize = .small
        let star = NSButton(title: L10n.starPromptStar, target: Self.self, action: #selector(Self.starTapped))
        star.controlSize = .small
        star.bezelColor = Brand.accent
        star.keyEquivalent = "\r"

        let buttons = NSStackView(views: [NSView(), later, star])
        buttons.spacing = 8
        let text = NSStackView(views: [title, message, buttons])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 4
        text.setCustomSpacing(10, after: message)
        let row = NSStackView(views: [icon, text])
        row.alignment = .top
        row.spacing = 12
        row.edgeInsets = NSEdgeInsets(top: 14, left: 14, bottom: 12, right: 14)
        row.translatesAutoresizingMaskIntoConstraints = false

        // Text column width is fixed so wrapping labels know where to break.
        let textWidth = width - 14 - 40 - 12 - 14
        title.preferredMaxLayoutWidth = textWidth
        message.preferredMaxLayoutWidth = textWidth
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 40),
            icon.heightAnchor.constraint(equalToConstant: 40),
            text.widthAnchor.constraint(equalToConstant: textWidth),
            buttons.widthAnchor.constraint(equalTo: text.widthAnchor),
        ])
        let size = NSSize(width: width, height: row.fittingSize.height)
        glass.frame = NSRect(origin: .zero, size: size)
        glass.layoutSubtreeIfNeeded()
        glass.contentView.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: glass.contentView.leadingAnchor),
            row.topAnchor.constraint(equalTo: glass.contentView.topAnchor),
        ])
        contentView = glass
        setContentSize(size)
    }

    @objc private static func starTapped() {
        NSWorkspace.shared.open(repoURL)
        close()
    }

    @objc private static func dismissTapped() {
        close()
    }
}
