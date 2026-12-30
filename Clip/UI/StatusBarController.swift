import AppKit

class StatusBarController: NSObject {
    private var statusItem: NSStatusItem
    private let onTakeScreenshot: () -> Void
    private let onTakeFullScreenScreenshot: () -> Void
    private let onRecord: () -> Void
    private let onCopyImageText: () -> Void
    private let onColorPicker: () -> Void
    private let onOpenSettings: () -> Void

    init(
        onTakeScreenshot: @escaping () -> Void,
        onTakeFullScreenScreenshot: @escaping () -> Void,
        onRecord: @escaping () -> Void,
        onCopyImageText: @escaping () -> Void,
        onColorPicker: @escaping () -> Void,
        onOpenSettings: @escaping () -> Void
    ) {
        self.onTakeScreenshot = onTakeScreenshot
        self.onTakeFullScreenScreenshot = onTakeFullScreenScreenshot
        self.onRecord = onRecord
        self.onCopyImageText = onCopyImageText
        self.onColorPicker = onColorPicker
        self.onOpenSettings = onOpenSettings

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.isVisible = true

        super.init()

        if let button = statusItem.button {
            button.image = Self.statusBarIcon()
            button.imagePosition = .imageOnly
            button.imageScaling = .scaleProportionallyDown
        }

        setupMenu()

        NotificationCenter.default.addObserver(forName: .languageDidChange, object: nil, queue: .main) { [weak self] _ in
            self?.setupMenu()
        }
        NotificationCenter.default.addObserver(forName: .hotkeyDidChange, object: nil, queue: .main) { [weak self] _ in
            self?.setupMenu()
        }
        NotificationCenter.default.addObserver(forName: .closedPinDidChange, object: nil, queue: .main) { [weak self] _ in
            self?.setupMenu()
        }
        NotificationCenter.default.addObserver(forName: .pinClickThroughDidChange, object: nil, queue: .main) { [weak self] _ in
            self?.setupMenu()
        }
    }

    enum RecordingState { case idle, recording, paused }

    var onQuit: (() -> Void)?
    var onStopRecording: (() -> Void)?
    var onTogglePauseRecording: (() -> Void)?
    var onDiscardRecording: (() -> Void)?
    var recordingState: RecordingState = .idle {
        didSet {
            guard recordingState != oldValue else { return }
            showStateIcon()
            setupMenu()
        }
    }

    private func showStateIcon() {
        statusItem.button?.image = recordingState == .idle ? Self.statusBarIcon() : Self.recordingIcon()
    }

    private var clientCaptureEnd: DispatchWorkItem?

    /// An AI client took a capture: a camera for a second, longer while more follow.
    func noteClientCapture() {
        clientCaptureEnd?.cancel()
        let image = NSImage(systemSymbolName: "camera.fill", accessibilityDescription: "Clip")?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 15, weight: .regular))
        image?.isTemplate = true
        statusItem.button?.image = image
        let end = DispatchWorkItem { [weak self] in self?.showStateIcon() }
        clientCaptureEnd = end
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: end)
    }

    var onRestoreDiscardedEdit: (() -> Void)?
    var canRestoreDiscardedEdit = false {
        didSet { if canRestoreDiscardedEdit != oldValue { setupMenu() } }
    }
    @objc private func restoreDiscardedEdit() { onRestoreDiscardedEdit?() }

    private func setupMenu() {
        statusItem.menu = makeMenu()
    }

    /// While recording, its controls come first and the capture commands are
    /// dimmed: they would stop the recording instead of doing what they say.
    func makeMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let isRecording = recordingState != .idle

        if isRecording {
            func add(_ title: String, _ symbol: String, _ action: Selector) -> NSMenuItem {
                let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
                item.target = self
                item.image = Self.menuIcon(systemName: symbol)
                menu.addItem(item)
                return item
            }
            HotkeyManager.applyToMenuItem(add(L10n.recordingStop, "stop.fill", #selector(stopRecording)))
            _ = recordingState == .paused
                ? add(L10n.recordingResume, "play.fill", #selector(togglePauseRecording))
                : add(L10n.recordingPause, "pause.fill", #selector(togglePauseRecording))
            _ = add(L10n.recordingDiscard, "trash", #selector(discardRecording))
            menu.addItem(.separator())
        }
        let firstCaptureItem = menu.items.count

        let screenshotItem = NSMenuItem(title: L10n.takeScreenshot, action: #selector(takeScreenshot), keyEquivalent: "")
        screenshotItem.target = self
        screenshotItem.image = Self.menuIcon(systemName: "crop")
        if !isRecording { HotkeyManager.applyToMenuItem(screenshotItem) }
        menu.addItem(screenshotItem)

        let fullScreenItem = NSMenuItem(title: L10n.takeFullScreenScreenshot, action: #selector(takeFullScreenScreenshot), keyEquivalent: "")
        fullScreenItem.target = self
        fullScreenItem.image = Self.menuIcon(systemName: "display")
        HotkeyManager.applyFullScreenScreenshotToMenuItem(fullScreenItem)
        menu.addItem(fullScreenItem)

        let recordItem = NSMenuItem(title: L10n.record, action: #selector(record), keyEquivalent: "")
        recordItem.target = self
        recordItem.image = Self.menuIcon(systemName: "record.circle")
        HotkeyManager.applyRecordToMenuItem(recordItem)
        menu.addItem(recordItem)

        let ocrItem = NSMenuItem(title: L10n.copyImageTextShortcutHeader, action: #selector(copyImageText), keyEquivalent: "")
        ocrItem.target = self
        ocrItem.image = Self.menuIcon(systemName: "text.viewfinder")
        HotkeyManager.applyCopyImageTextToMenuItem(ocrItem)
        menu.addItem(ocrItem)

        let colorPickerItem = NSMenuItem(title: L10n.colorPicker, action: #selector(colorPicker), keyEquivalent: "")
        colorPickerItem.target = self
        colorPickerItem.image = Self.menuIcon(systemName: "eyedropper")
        HotkeyManager.applyColorPickerToMenuItem(colorPickerItem)
        menu.addItem(colorPickerItem)

        let pinClipboardItem = NSMenuItem(title: L10n.pinClipboardShortcutHeader, action: #selector(pinClipboard), keyEquivalent: "")
        pinClipboardItem.target = self
        pinClipboardItem.image = Self.menuIcon(systemName: "pin")
        HotkeyManager.applyPinClipboardToMenuItem(pinClipboardItem)
        menu.addItem(pinClipboardItem)

        let reopenPinItem = NSMenuItem(title: L10n.pinReopenClosed, action: #selector(reopenClosedPin), keyEquivalent: "")
        reopenPinItem.target = self
        reopenPinItem.image = Self.menuIcon(systemName: "pin.circle")
        menu.addItem(reopenPinItem)
        if isRecording {
            menu.items[firstCaptureItem...].forEach { $0.isEnabled = false }
        }
        reopenPinItem.isEnabled = PinWindowManager.shared.canReopenClosedPin

        // Always listed, dimmed when there is nothing to restore, so people
        // learn that these ways back exist.
        let restoreMouseItem = NSMenuItem(title: L10n.pinRestoreMouse, action: #selector(restorePinMouse), keyEquivalent: "")
        restoreMouseItem.target = self
        restoreMouseItem.image = Self.menuIcon(systemName: "cursorarrow.click")
        restoreMouseItem.isEnabled = PinWindowManager.shared.hasClickThroughPins
        menu.addItem(restoreMouseItem)

        let restoreEditItem = NSMenuItem(title: L10n.restoreDiscardedEdit, action: #selector(restoreDiscardedEdit), keyEquivalent: "")
        restoreEditItem.target = self
        restoreEditItem.image = Self.menuIcon(systemName: "arrow.uturn.backward")
        restoreEditItem.isEnabled = canRestoreDiscardedEdit && !isRecording
        menu.addItem(restoreEditItem)

        menu.addItem(NSMenuItem.separator())

        let settingsItem = NSMenuItem(title: L10n.settings, action: #selector(openSettings), keyEquivalent: ",")
        settingsItem.target = self
        settingsItem.image = Self.menuIcon(systemName: "gearshape")
        menu.addItem(settingsItem)

        let updateItem = NSMenuItem(title: L10n.checkForUpdates, action: #selector(checkForUpdates), keyEquivalent: "")
        updateItem.target = self
        updateItem.image = Self.menuIcon(systemName: "arrow.triangle.2.circlepath")
        menu.addItem(updateItem)

        menu.addItem(NSMenuItem.separator())

        let quitItem = NSMenuItem(title: L10n.quitApp, action: #selector(quit), keyEquivalent: "q")
        quitItem.target = self
        quitItem.image = Self.menuIcon(systemName: "power")
        menu.addItem(quitItem)

        return menu
    }

    private static func recordingIcon() -> NSImage? {
        let image = NSImage(systemSymbolName: "stop.circle", accessibilityDescription: "Clip, \(L10n.recordingStop)")?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 16, weight: .regular))
        image?.isTemplate = true
        return image
    }

    fileprivate static func menuIcon(systemName: String) -> NSImage? {
        let config = NSImage.SymbolConfiguration(pointSize: 14, weight: .regular)
        let image = NSImage(systemSymbolName: systemName, accessibilityDescription: nil)?
            .withSymbolConfiguration(config)
        image?.isTemplate = true
        return image
    }

    private static func statusBarIcon() -> NSImage {
        let size = NSSize(width: 20, height: 20)
        if let url = Bundle.main.url(forResource: "MenuBarIcon", withExtension: "svg"),
           let image = NSImage(contentsOf: url) {
            image.size = size
            image.isTemplate = true
            // The SVG carries no description; VoiceOver would announce an
            // unlabeled image in the menu bar.
            image.accessibilityDescription = "Clip"
            return image
        }

        let image = NSImage(systemSymbolName: "camera.viewfinder", accessibilityDescription: "Clip")
            ?? NSImage(size: size)
        image.size = size
        image.isTemplate = true
        return image
    }

    @objc private func quit() { onQuit?() }
    @objc private func stopRecording() { onStopRecording?() }
    @objc private func togglePauseRecording() { onTogglePauseRecording?() }
    @objc private func discardRecording() { onDiscardRecording?() }
    @objc private func reopenClosedPin() { PinWindowManager.shared.reopenClosedPin() }
    @objc private func takeScreenshot() { onTakeScreenshot() }
    @objc private func takeFullScreenScreenshot() { onTakeFullScreenScreenshot() }
    @objc private func record() { onRecord() }
    @objc private func copyImageText() { onCopyImageText() }
    @objc private func colorPicker() { onColorPicker() }
    @objc private func pinClipboard() { PinLauncher.pinClipboardImage() }
    @objc private func restorePinMouse() { PinWindowManager.shared.restoreMouseForAllPins() }
    @objc private func openSettings() { onOpenSettings() }
    @objc private func checkForUpdates() { UpdateChecker.checkInteractively() }

    func setMenuBarVisible(_ visible: Bool) {
        statusItem.isVisible = visible
    }
}
