import AppKit

/// How a screenshot's corners are cut.
enum CornerChoice: Equatable {
    /// The clicked window's own outline.
    case automatic
    /// A radius in image points; 0 keeps square corners.
    case custom(CGFloat)
}

/// Positions for the size/corner bar and its slider panel. View coordinates,
/// y up.
enum CornerControlPlacement {
    private static let margin: CGFloat = 8

    private static func safeArea(_ bounds: NSRect, topInset: CGFloat) -> NSRect {
        var area = bounds.insetBy(dx: margin, dy: 2)
        area.size.height -= max(0, topInset)
        return area
    }

    /// Above the selection's top-left corner; inside it when the selection
    /// reaches the top of the screen or the toolbar sits there.
    static func infoBar(size: NSSize, selection: NSRect, bounds: NSRect, topInset: CGFloat, avoiding: [NSRect]) -> NSRect {
        let area = safeArea(bounds, topInset: topInset)
        let x = max(area.minX, min(area.maxX - size.width, selection.minX))
        let above = NSRect(origin: NSPoint(x: x, y: selection.maxY + 6), size: size)
        if above.maxY <= area.maxY, !avoiding.contains(where: above.intersects) { return above }
        let y = min(selection.maxY, area.maxY) - size.height - margin
        var inside = NSRect(
            x: max(area.minX, min(area.maxX - size.width, max(selection.minX, bounds.minX) + 10)),
            y: max(area.minY, y), width: size.width, height: size.height
        )
        for obstacle in avoiding.sorted(by: { $0.maxY > $1.maxY }) where obstacle.intersects(inside) {
            inside.origin.y = max(area.minY, obstacle.minY - size.height - 6)
        }
        return inside
    }

    /// Above the bar, so the corner being adjusted stays visible; beside or
    /// below it when there is no room.
    static func panel(size: NSSize, bar: NSRect, bounds: NSRect, topInset: CGFloat, avoiding: [NSRect]) -> NSRect {
        let area = safeArea(bounds, topInset: topInset)
        func clamped(_ x: CGFloat, _ y: CGFloat) -> NSRect {
            NSRect(x: max(area.minX, min(area.maxX - size.width, x)),
                   y: max(area.minY, min(area.maxY - size.height, y)), width: size.width, height: size.height)
        }
        let candidates = [
            NSPoint(x: bar.minX, y: bar.maxY + 6),
            NSPoint(x: bar.maxX + 6, y: bar.midY - size.height / 2),
            NSPoint(x: bar.minX, y: bar.minY - size.height - 6)
        ].map { clamped($0.x, $0.y) }
        return candidates.first { rect in
            !rect.intersects(bar) && !avoiding.contains(where: rect.intersects)
        } ?? candidates[0]
    }
}

/// The dark label above the selection: position and size, plus a clickable
/// cell with the current corner setting.
final class SelectionInfoBar: NSView {
    var onToggle: (() -> Void)?
    var onApplyLast: (() -> Void)?

    private var label = NSAttributedString()
    private var value = ""
    private var isOpen = false
    private var isHovering = false { didSet { needsDisplay = true } }
    private let padding: CGFloat = 8
    private let iconSize: CGFloat = 9
    private let iconGap: CGFloat = 5

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private var valueText: NSAttributedString {
        NSAttributedString(string: value, attributes: [
            .font: Brand.monoDigits(11, weight: .medium), .foregroundColor: Brand.onLabel
        ])
    }

    private var labelWidth: CGFloat { ceil(label.size().width) + padding * 2 }
    private var cellRect: NSRect {
        NSRect(x: labelWidth, y: 0, width: bounds.width - labelWidth, height: bounds.height)
    }

    var preferredSize: NSSize {
        NSSize(
            width: labelWidth + padding + iconSize + iconGap + ceil(valueText.size().width) + padding + 2,
            height: 22
        )
    }

    func update(label: NSAttributedString, choice: CornerChoice, isOpen: Bool) {
        self.label = label
        self.isOpen = isOpen
        switch choice {
        case .automatic: value = L10n.cornerAutomatic
        case .custom(let radius): value = "\(Int(radius.rounded()))"
        }
        toolTip = L10n.cornerRadius
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let highContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let pill = NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2)
        (highContrast ? Brand.labelBackgroundHighContrast : Brand.labelBackground).setFill()
        pill.fill()

        let cell = cellRect
        if isOpen || isHovering {
            context.saveGState()
            pill.addClip()
            Brand.onLabel.withAlphaComponent(isOpen ? 0.24 : 0.14).setFill()
            cell.fill()
            context.restoreGState()
        }
        Brand.onLabel.withAlphaComponent(highContrast ? 0.5 : 0.22).setFill()
        NSRect(x: cell.minX, y: 5, width: Brand.hairline, height: bounds.height - 10).fill()

        label.draw(at: NSPoint(x: padding, y: (bounds.height - label.size().height) / 2))

        // A top-left corner: the shape being set.
        let icon = NSRect(x: cell.minX + padding, y: bounds.midY - iconSize / 2, width: iconSize, height: iconSize)
        let arc = NSBezierPath()
        arc.move(to: NSPoint(x: icon.minX, y: icon.minY))
        arc.line(to: NSPoint(x: icon.minX, y: icon.maxY - 6))
        arc.appendArc(withCenter: NSPoint(x: icon.minX + 6, y: icon.maxY - 6), radius: 6, startAngle: 180, endAngle: 90, clockwise: true)
        arc.line(to: NSPoint(x: icon.maxX, y: icon.maxY))
        arc.lineWidth = 1.4
        arc.lineCapStyle = .round
        Brand.onLabel.setStroke()
        arc.stroke()

        let text = valueText
        text.draw(at: NSPoint(x: icon.maxX + iconGap, y: (bounds.height - text.size().height) / 2))

        let rim = bounds.insetBy(dx: 0.5, dy: 0.5)
        let rimPath = NSBezierPath(roundedRect: rim, xRadius: rim.height / 2, yRadius: rim.height / 2)
        Brand.onLabel.withAlphaComponent(highContrast ? 0.4 : 0.16).setStroke()
        rimPath.lineWidth = Brand.hairline
        rimPath.stroke()
    }

    // Swallows clicks on the size text too: outside the selection they would
    // otherwise reach the dimmed area, where a double-click suspends the edit.
    override func mouseDown(with event: NSEvent) {
        guard cellRect.contains(convert(event.locationInWindow, from: nil)) else { return }
        if event.clickCount == 2 { onApplyLast?() } else if event.clickCount == 1 { onToggle?() }
    }
    override func mouseDragged(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {}

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: cellRect, options: [.mouseEnteredAndExited, .activeAlways], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { isHovering = true }
    override func mouseExited(with event: NSEvent) { isHovering = false }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityLabel() -> String? { L10n.cornerRadius }
    override func accessibilityValue() -> Any? { value }
    override func accessibilityPerformPress() -> Bool { onToggle?(); return true }
}

/// Square, follow window, a slider and an exact number.
final class CornerRadiusPanel: NSView, NSTextFieldDelegate {
    var onChoose: ((CornerChoice) -> Void)?
    /// The panel is done with the keyboard; give it back to the editor.
    var onReleaseFocus: (() -> Void)?

    static let sliderLimit: CGFloat = 60
    private let squareButton = CornerPillButton(title: L10n.cornerSquare)
    private let followButton = CornerPillButton(title: L10n.cornerFollowWindow)
    private let slider = HUDSlider(value: 0, minValue: 0, maxValue: 60, target: nil, action: nil)
    private let field = NSTextField(string: "0")
    private var maximum: CGFloat = 0
    private var shown: CGFloat = 0

    var isEditingValue: Bool { field.currentEditor() != nil }

    init(allowsAutomatic: Bool) {
        super.init(frame: .zero)
        var x: CGFloat = 10
        let height: CGFloat = 36
        func place(_ view: NSView, width: CGFloat, height viewHeight: CGFloat, gap: CGFloat = 6) {
            view.frame = NSRect(x: x, y: (height - viewHeight) / 2, width: width, height: viewHeight)
            addSubview(view)
            x += width + gap
        }
        place(squareButton, width: squareButton.preferredWidth, height: 24)
        if allowsAutomatic { place(followButton, width: followButton.preferredWidth, height: 24) }
        x += 4
        slider.isContinuous = true
        slider.target = self
        slider.action = #selector(sliderChanged)
        slider.onEditingEnded = { [weak self] in self?.onReleaseFocus?() }
        slider.setAccessibilityLabel(L10n.cornerRadius)
        place(slider, width: 150, height: HUDSlider.preferredHeight, gap: 8)
        field.alignment = .right
        field.font = Brand.monoDigits(12, weight: .medium)
        field.bezelStyle = .roundedBezel
        field.delegate = self
        field.setAccessibilityLabel(L10n.cornerRadius)
        place(field, width: 46, height: 22, gap: 10)
        setFrameSize(NSSize(width: x, height: height))
        squareButton.onPress = { [weak self] in self?.choose(.custom(0)) }
        followButton.onPress = { [weak self] in self?.choose(.automatic) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {}
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }

    override func draw(_ dirtyRect: NSRect) {
        CaptureChrome.drawPlate(for: self, in: bounds.insetBy(dx: CaptureChrome.plateInset, dy: CaptureChrome.plateInset), cornerRadius: 8)
    }

    /// `radius` is what the corners look like now, measured for `.automatic`.
    func update(choice: CornerChoice, radius: CGFloat, maximum: CGFloat) {
        self.maximum = maximum
        shown = radius.rounded()
        slider.maxValue = Double(max(1, min(maximum, Self.sliderLimit)))
        slider.doubleValue = Double(shown)
        squareButton.isOn = choice == .custom(0)
        followButton.isOn = choice == .automatic
        let text = "\(Int(shown))"
        if let editor = field.currentEditor() {
            if editor.string != text { editor.string = text; editor.selectAll(nil) }
        } else {
            field.stringValue = text
        }
    }

    private func choose(_ choice: CornerChoice) {
        onChoose?(choice)
        onReleaseFocus?()
    }

    @objc private func sliderChanged() {
        onChoose?(.custom(CGFloat(slider.doubleValue.rounded())))
    }

    private func commitField() {
        let digits = (field.currentEditor()?.string ?? field.stringValue).filter(\.isNumber)
        guard let number = Int(digits), CGFloat(number) != shown else {
            update(choice: currentChoice, radius: shown, maximum: maximum)
            return
        }
        onChoose?(.custom(min(maximum, CGFloat(number))))
    }

    /// Applies a number still being typed, for actions that do not take the
    /// focus away from the field (toolbar buttons, double-tap ⌘).
    func commitPendingValue() {
        if isEditingValue { commitField() }
    }

    private var currentChoice: CornerChoice { followButton.isOn ? .automatic : .custom(shown) }

    func controlTextDidEndEditing(_ notification: Notification) { commitField() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        let step: CGFloat
        switch selector {
        case #selector(NSResponder.moveUp(_:)): step = 1
        case #selector(NSResponder.moveDown(_:)): step = -1
        case #selector(NSResponder.moveUpAndModifySelection(_:)): step = 10
        case #selector(NSResponder.moveDownAndModifySelection(_:)): step = -10
        case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.cancelOperation(_:)):
            // Both leave the field; neither finishes nor cancels the capture.
            onReleaseFocus?()
            return true
        default: return false
        }
        let base = Int(textView.string.filter(\.isNumber)).map { CGFloat($0) } ?? shown
        onChoose?(.custom(max(0, min(maximum, base + step))))
        return true
    }
}

private final class CornerPillButton: NSView {
    var onPress: (() -> Void)?
    var isOn = false { didSet { needsDisplay = true } }
    private let title: String

    init(title: String) {
        self.title = title
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private var text: NSAttributedString {
        NSAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .medium),
            .foregroundColor: isOn ? Brand.onAccent : Brand.text
        ])
    }
    var preferredWidth: CGFloat { ceil(text.size().width) + 20 }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { onPress?() }

    override func draw(_ dirtyRect: NSRect) {
        (isOn ? Brand.accent : Brand.selectedFill).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
        let size = text.size()
        text.draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2))
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .radioButton }
    override func accessibilityLabel() -> String? { title }
    override func accessibilityValue() -> Any? { isOn }
    override func accessibilityPerformPress() -> Bool { onPress?(); return true }
}
