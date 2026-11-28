import AppKit
import Carbon

/// Draws mouse clicks and keyboard shortcuts on top of the recorded region
/// so viewers can see what was pressed. The panel is not excluded from the
/// recording filter, so whatever it shows ends up in the video.
///
/// Privacy: plain typing is never shown. Only combinations with ⌘, ⌃ or ⌥,
/// and named keys such as Return, Esc, Tab, Delete, arrows and F-keys.
final class RecordingInputOverlay {
    private let panel: NSPanel
    private let rootLayer = CALayer()
    private let keyLabel = KeyCapsuleView()
    private var monitors: [Any] = []
    private var keyHideWorkItem: DispatchWorkItem?

    init(screenRect: NSRect) {
        panel = NSPanel(
            contentRect: screenRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .screenSaver
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.isReleasedWhenClosed = false

        let content = NSView(frame: NSRect(origin: .zero, size: screenRect.size))
        content.wantsLayer = true
        content.layer = rootLayer
        rootLayer.frame = content.bounds
        panel.contentView = content

        keyLabel.isHidden = true
        content.addSubview(keyLabel)
    }

    func show() {
        panel.orderFrontRegardless()
        let mouseMask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: mouseMask, handler: { [weak self] event in
            self?.showClick(at: NSEvent.mouseLocation, isSecondary: event.type != .leftMouseDown)
        }) { monitors.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: mouseMask, handler: { [weak self] event in
            self?.showClick(at: NSEvent.mouseLocation, isSecondary: event.type != .leftMouseDown)
            return event
        }) { monitors.append(local) }
        if let keys = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            self?.handleKey(event)
        }) { monitors.append(keys) }
        if let localKeys = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            self?.handleKey(event)
            return event
        }) { monitors.append(localKeys) }
    }

    func close() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
        keyHideWorkItem?.cancel()
        panel.orderOut(nil)
    }

    var windowNumber: Int { panel.windowNumber }

    // MARK: - Clicks

    private func showClick(at screenPoint: NSPoint, isSecondary: Bool) {
        guard panel.frame.contains(screenPoint) else { return }
        let point = NSPoint(x: screenPoint.x - panel.frame.minX, y: screenPoint.y - panel.frame.minY)
        let ring = CAShapeLayer()
        let radius: CGFloat = 18
        ring.path = CGPath(ellipseIn: CGRect(x: -radius, y: -radius, width: radius * 2, height: radius * 2), transform: nil)
        ring.position = point
        let color = isSecondary ? Brand.alert : Brand.accent
        ring.fillColor = color.withAlphaComponent(0.25).cgColor
        ring.strokeColor = color.cgColor
        ring.lineWidth = 3
        ring.contentsScale = panel.backingScaleFactor
        rootLayer.addSublayer(ring)

        let scale = CABasicAnimation(keyPath: "transform.scale")
        scale.fromValue = 0.4
        scale.toValue = 1.0
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        let group = CAAnimationGroup()
        group.animations = [scale, fade]
        group.duration = 0.5
        group.timingFunction = CAMediaTimingFunction(name: .easeOut)
        group.fillMode = .forwards
        group.isRemovedOnCompletion = false
        CATransaction.begin()
        CATransaction.setCompletionBlock { ring.removeFromSuperlayer() }
        ring.add(group, forKey: "click")
        CATransaction.commit()
    }

    // MARK: - Keys

    private func handleKey(_ event: NSEvent) {
        guard let text = Self.displayText(
            keyCode: event.keyCode,
            modifiers: event.modifierFlags,
            charactersIgnoringModifiers: event.charactersIgnoringModifiers
        ) else { return }
        keyLabel.text = text
        let size = keyLabel.fittingSize
        let bounds = panel.contentView?.bounds ?? .zero
        keyLabel.frame = NSRect(
            x: (bounds.width - size.width) / 2,
            y: min(32, max(8, bounds.height * 0.08)),
            width: size.width,
            height: size.height
        )
        keyLabel.isHidden = false
        keyLabel.alphaValue = 1
        keyHideWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.25
                self?.keyLabel.animator().alphaValue = 0
            }
        }
        keyHideWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: work)
    }

    private static let namedKeys: [UInt16: String] = [
        UInt16(kVK_Return): "↩", UInt16(kVK_ANSI_KeypadEnter): "⌤", UInt16(kVK_Escape): "⎋",
        UInt16(kVK_Tab): "⇥", UInt16(kVK_Delete): "⌫", UInt16(kVK_ForwardDelete): "⌦",
        UInt16(kVK_Space): "Space", UInt16(kVK_LeftArrow): "←", UInt16(kVK_RightArrow): "→",
        UInt16(kVK_UpArrow): "↑", UInt16(kVK_DownArrow): "↓", UInt16(kVK_Home): "↖",
        UInt16(kVK_End): "↘", UInt16(kVK_PageUp): "⇞", UInt16(kVK_PageDown): "⇟",
        UInt16(kVK_F1): "F1", UInt16(kVK_F2): "F2", UInt16(kVK_F3): "F3", UInt16(kVK_F4): "F4",
        UInt16(kVK_F5): "F5", UInt16(kVK_F6): "F6", UInt16(kVK_F7): "F7", UInt16(kVK_F8): "F8",
        UInt16(kVK_F9): "F9", UInt16(kVK_F10): "F10", UInt16(kVK_F11): "F11", UInt16(kVK_F12): "F12",
    ]

    /// Text shown for a key press, or nil when it is plain typing. Space is
    /// only shown with a modifier, since on its own it is typing too.
    static func displayText(
        keyCode: UInt16,
        modifiers: NSEvent.ModifierFlags,
        charactersIgnoringModifiers: String?
    ) -> String? {
        let mods = modifiers.intersection([.command, .option, .control, .shift])
        let hasCommandLike = !mods.intersection([.command, .option, .control]).isEmpty
        let named = namedKeys[keyCode]
        if !hasCommandLike {
            guard let named, keyCode != UInt16(kVK_Space) else { return nil }
        }
        var prefix = ""
        if mods.contains(.control) { prefix += "⌃" }
        if mods.contains(.option) { prefix += "⌥" }
        if mods.contains(.shift) { prefix += "⇧" }
        if mods.contains(.command) { prefix += "⌘" }
        let key: String
        if let named {
            key = named
        } else if let chars = charactersIgnoringModifiers, !chars.isEmpty,
                  chars.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) {
            key = chars.uppercased()
        } else {
            key = HotkeyManager.keyString(UInt32(keyCode))
        }
        return prefix + key
    }
}

/// Dark rounded capsule with large white key glyphs.
private final class KeyCapsuleView: NSView {
    private let label = NSTextField(labelWithString: "")

    var text: String {
        get { label.stringValue }
        set { label.stringValue = newValue; invalidateIntrinsicContentSize() }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = Brand.labelBackground.cgColor
        layer?.cornerRadius = Brand.radiusLarge
        label.font = NSFont.systemFont(ofSize: 28, weight: .semibold)
        label.textColor = .white
        label.alignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -18),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}
