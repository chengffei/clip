import AppKit
import AVFoundation
import UniformTypeIdentifiers

class AppDelegate: NSObject, NSApplicationDelegate {

    private var statusBarController: StatusBarController!
    private var keyMonitor: KeyMonitor!
    private var overlayController: OverlayWindowController?
    private var recordingEngine: RecordingEngine? {
        didSet { statusBarController?.recordingState = recordingEngine == nil ? .idle : .recording }
    }
    private var recordingHUDPanel: RecordingHUDPanel?
    private var recordingBorderPanel: RecordingBorderPanel?
    private var recordingInputOverlay: RecordingInputOverlay?
    /// An AI client asked the user to frame something (MCP capture_interactive).
    private var mcpInteractive: MCPInteractiveRequest?
    private struct MCPInteractiveRequest {
        let completion: (NSImage?) -> Void
        /// `LatestCapture` generation when `overlay` opened. What the user
        /// captures before that is not meant for the AI.
        var generation: Int
        let scrolling: Bool
        let id: UUID
        /// False once the client has gone away or cancelled.
        let isWaiting: () -> Bool
        /// The one overlay opened for this request. Anything else the user
        /// finishes meanwhile (an older edit, a pin) stays theirs.
        weak var overlay: OverlayWindowController?
    }
    var overlayForTesting: OverlayWindowController? { overlayController }
    private var overlayIsForAI: Bool {
        guard let overlay = mcpInteractive?.overlay else { return false }
        return overlay === overlayController
    }
    /// Outline of the clicked window, kept until the take is saved.
    private var recordingShape: WindowShapeMask?
    private var recordingScreenRect: NSRect = .zero
    private var recordingScreen: NSScreen?
    private var recordingDiscardRequested = false
    /// A finished take that is not in its final place yet (save panel open or
    /// GIF export running). Quitting saves it instead of losing it.
    private var pendingTake: URL?
    private var quitAfterRecording = false
    private var discardedEditDraft: OverlayWindowController.SuspendedEditDraft?
    private var discardedEditExpiry: DispatchWorkItem?
    private var appInitialized = false
    private var pendingReopenSettingsWorkItem: DispatchWorkItem?
    private var startupDialogShown = false

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        return false
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        FileLog.write("launch accessibility=\(AppPermissions.accessibilityGranted) screenRecording=\(AppPermissions.screenRecordingGranted)")
        if let running = RunningCopy.earlier() {
            // Two copies would both answer ⌘⌘ and fight over the MCP socket.
            FileLog.write("another copy is running (pid \(running.processIdentifier)), handing over")
            RunningCopy.show(running) { NSApp.terminate(nil) }
            return
        }
        Defaults.removeRetiredKeys()
        MCPBridgeServer.shared.applyPreference()

        if AppPermissions.accessibilityGranted {
            // Start as soon as the ⌘⌘ trigger can work. Screen Recording is
            // requested on first capture; surface the permissions tab now if
            // it is still missing so the user is not left with a silent app.
            initializeApp()
            if !AppPermissions.screenRecordingGranted {
                configuredSettingsController().showAsSettings(focusingPermissions: true)
            }
        } else {
            showStartupDialog()
        }
    }

    func applicationDidChangeScreenParameters(_ notification: Notification) {
        guard appInitialized else { return }
        overlayController?.screenParametersDidChange()
        let displayIDs = Set(NSScreen.screens.compactMap { screen in
            screen.deviceDescription[
                NSDeviceDescriptionKey("NSScreenNumber")
            ] as? CGDirectDisplayID
        })
        ScreenSnapshotProvider.shared.invalidateAndPrewarm(displayIDs: displayIDs)
        OverlayWindowController.invalidateAndPrewarmPresentationSurfaces()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if appInitialized {
            scheduleSettingsOpenFromReopen()
        } else {
            showStartupDialog()
        }
        return false
    }

    private func showStartupDialog() {
        startupDialogShown = true
        let settingsController = configuredSettingsController()
        settingsController.showAsStartupDialog()
    }

    private func configuredSettingsController() -> SettingsWindowController {
        let settingsController = SettingsWindowController.shared
        settingsController.onMenuBarToggle = { [weak self] visible in
            self?.statusBarController?.setMenuBarVisible(visible)
        }
        settingsController.onLaunch = { [weak self] in
            self?.startupDialogShown = false
            self?.initializeApp()
        }
        return settingsController
    }

    private func initializeApp() {
        guard !appInitialized else { return }
        appInitialized = true

        OverlayWindowController.prewarmPresentationSurfaces()
        if AppPermissions.screenRecordingGranted {
            ScreenSnapshotProvider.shared.prewarm()
        }
        statusBarController = StatusBarController(
            onTakeScreenshot: { [weak self] in
                self?.handleTrigger(
                    triggerContext: CaptureTriggerContext(source: .menu)
                )
            },
            onTakeFullScreenScreenshot: { [weak self] in self?.handleFullScreenScreenshotTrigger() },
            onRecord: { [weak self] in self?.handleRecordingTrigger() },
            onCopyImageText: { [weak self] in self?.handleCopyImageTextTrigger() },
            onColorPicker: { [weak self] in self?.handleColorPickerTrigger() },
            onOpenSettings: { [weak self] in self?.openSettings() }
        )
        statusBarController.setMenuBarVisible(Defaults.showMenuBar)
        MCPBridgeServer.shared.onCapture = { [weak self] in self?.statusBarController.noteClientCapture() }
        statusBarController.onQuit = { [weak self] in self?.requestQuit() }
        statusBarController.onStopRecording = { [weak self] in self?.stopRecordingAndSave() }
        statusBarController.onTogglePauseRecording = { [weak self] in
            guard let self, let engine = self.recordingEngine else { return }
            if self.statusBarController.recordingState == .paused {
                engine.resumeRecording()
            } else {
                engine.pauseRecording()
            }
        }
        statusBarController.onDiscardRecording = { [weak self] in
            self?.recordingDiscardRequested = true
            self?.stopRecordingAndSave()
        }
        statusBarController.onRestoreDiscardedEdit = { [weak self] in self?.restoreDiscardedEdit() }
        OCRService.warmUp()
        recoverUnsavedRecordings()

        keyMonitor = KeyMonitor(
            onTrigger: { [weak self] context in
                guard let self else {
                    context.finish(.ignored)
                    return
                }
                self.handleDoubleTapCommand(triggerContext: context)
            }
        )
        keyMonitor?.onFirstTapReleased = { [weak self] in
            self?.beginSpeculativeSnapshot()
        }

        NotificationCenter.default.addObserver(
            forName: .hotkeyDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.applyHotkeyState()
        }
        applyHotkeyState()
    }

    private func applyHotkeyState() {
        if HotkeyManager.shared.isRecording {
            HotkeyManager.shared.unregister()
            unregisterNonScreenshotHotkeys()
            keyMonitor?.isEnabled = false
            return
        }

        if recordingEngine != nil {
            unregisterNonScreenshotHotkeys()
            keyMonitor?.isEnabled = true
            keyMonitor?.isRegularDoubleTapEnabled = !Defaults.hasCustomScreenshotHotkey
            if Defaults.hasCustomScreenshotHotkey {
                HotkeyManager.shared.register { [weak self] context in
                    guard let self else {
                        context.finish(.ignored)
                        return
                    }
                    self.stopRecordingAndSave()
                    context.finish(.rerouted)
                }
            } else {
                HotkeyManager.shared.unregister()
            }
            return
        }

        keyMonitor?.isEnabled = true
        if Defaults.hasCustomScreenshotHotkey {
            HotkeyManager.shared.register { [weak self] context in
                guard let self else {
                    context.finish(.ignored)
                    return
                }
                self.handleTrigger(fromShortcut: true, triggerContext: context)
            }
        } else {
            HotkeyManager.shared.unregister()
        }

        // Double-tap ⌘ does two jobs: it's the default screenshot trigger
        // when no custom screenshot hotkey is set, and the default
        // copy-to-clipboard trigger while an overlay is up (when no custom
        // clipboard hotkey is set). Keep it live whenever either path needs it.
        let needsDoubleTap = !Defaults.hasCustomScreenshotHotkey
            || (overlayController != nil && !Defaults.hasCustomClipboardHotkey)
            // The AI prompts tell the user to double-tap ⌘, whatever they set.
            || mcpInteractive != nil
        keyMonitor?.isRegularDoubleTapEnabled = needsDoubleTap

        if Defaults.hasCustomQuickPinHotkey {
            HotkeyManager.shared.registerQuickPin { [weak self] in
                self?.handleQuickPinTrigger()
            }
        } else {
            HotkeyManager.shared.unregisterQuickPin()
        }

        if Defaults.hasCustomTextRecognitionHotkey {
            HotkeyManager.shared.registerTextRecognition { [weak self] in
                self?.handleTextRecognitionTrigger()
            }
        } else {
            HotkeyManager.shared.unregisterTextRecognition()
        }

        if Defaults.hasCustomCopyImageTextHotkey {
            HotkeyManager.shared.registerCopyImageText { [weak self] in
                self?.handleCopyImageTextTrigger()
            }
        } else {
            HotkeyManager.shared.unregisterCopyImageText()
        }

        if Defaults.hasCustomRecordHotkey {
            HotkeyManager.shared.registerRecord { [weak self] in
                self?.handleRecordingTrigger()
            }
        } else {
            HotkeyManager.shared.unregisterRecord()
        }

        if Defaults.hasCustomFullScreenScreenshotHotkey {
            HotkeyManager.shared.registerFullScreenScreenshot { [weak self] in
                self?.handleFullScreenScreenshotTrigger()
            }
        } else {
            HotkeyManager.shared.unregisterFullScreenScreenshot()
        }

        if Defaults.hasCustomColorPickerHotkey {
            HotkeyManager.shared.registerColorPicker { [weak self] in
                self?.handleColorPickerTrigger()
            }
        } else {
            HotkeyManager.shared.unregisterColorPicker()
        }

        if Defaults.hasCustomPinClipboardHotkey {
            HotkeyManager.shared.registerPinClipboard {
                PinLauncher.pinClipboardImage()
            }
        } else {
            HotkeyManager.shared.unregisterPinClipboard()
        }
    }

    private func unregisterNonScreenshotHotkeys() {
        HotkeyManager.shared.unregisterQuickPin()
        HotkeyManager.shared.unregisterTextRecognition()
        HotkeyManager.shared.unregisterCopyImageText()
        HotkeyManager.shared.unregisterRecord()
        HotkeyManager.shared.unregisterFullScreenScreenshot()
        HotkeyManager.shared.unregisterColorPicker()
        HotkeyManager.shared.unregisterPinClipboard()
    }

    /// A lone ⌘ tap may be the first half of ⌘⌘. Start the frozen-desktop
    /// snapshot now: the second tap usually lands 100–200ms later, and the
    /// snapshot (60–110ms warm) is then ready when the overlay appears
    /// instead of arriving after it. Unused snapshots are dropped once the
    /// double-tap window has passed.
    private func beginSpeculativeSnapshot() {
        guard overlayController == nil, recordingEngine == nil,
              !fullScreenCaptureInFlight,
              AppPermissions.screenRecordingGranted else { return }
        ScreenSnapshotProvider.shared.beginSpeculativeCapture(
            targets: OverlayWindowController.snapshotTargets(),
            lifetime: Defaults.doubleTapInterval + 0.25
        )
        // The overlay's surfaces may have been released while idle.
        OverlayWindowController.prewarmPresentationSurfaces()
    }

    /// KeyMonitor entry point for plain double-tap ⌘. While an overlay is
    /// active this is the default copy-to-clipboard hotkey; otherwise it falls
    /// through to the regular screenshot trigger.
    private func handleDoubleTapCommand(triggerContext: CaptureTriggerContext) {
        FileLog.write("doubleTap recording=\(recordingEngine != nil) overlay=\(overlayController != nil)")
        if recordingEngine != nil {
            stopRecordingAndSave()
            triggerContext.finish(.rerouted)
            return
        }
        if let overlay = overlayController {
            if !Defaults.hasCustomClipboardHotkey || overlayIsForAI {
                overlay.confirmFromKeyboard()
            }
            triggerContext.finish(.rerouted)
            return
        }
        handleTrigger(fromShortcut: true, triggerContext: triggerContext)
    }

    func handleTrigger(
        fromShortcut: Bool = false,
        triggerContext: CaptureTriggerContext? = nil
    ) {
        let context = triggerContext ?? CaptureTriggerContext(
            source: fromShortcut ? .keyboardShortcut : .programmatic
        )
        context.mark(.handleTrigger)

        if recordingEngine != nil {
            stopRecordingAndSave()
            context.finish(.rerouted)
            return
        }
        guard overlayController == nil, recordingEngine == nil else {
            context.finish(.ignored)
            return
        }
        startCapture(
            triggerContext: context,
            onFirstFramePresented: nil
        )
    }

    func handleRecordingTrigger() {
        guard overlayController == nil, recordingEngine == nil else { return }
        guard ensureScreenRecordingAccess() else { return }
        let focusRestorer = SourceAppFocusRestorer.captureFrontmostApplication()
        overlayController = OverlayWindowController(
            postCaptureAction: .record,
            onRecordingSelection: { [weak self] rect, screen, windowImage in
                self?.beginRecording(rect: rect, screen: screen, windowImage: windowImage)
            },
            onRequestFocusReturn: {
                focusRestorer.restore()
            },
            onComplete: { [weak self] finalImage in
                self?.handleEditCompletion(finalImage)
            }
        )
        overlayController?.activate()
        applyHotkeyState()
    }

    /// Select a screen region and pin it immediately after capture.
    /// `afterEdit` gets true when the user left without a result.
    @discardableResult
    func handlePinnedImageEditRequest(
        _ image: NSImage,
        beforePresent: () -> Void,
        afterEdit: @escaping (_ cancelled: Bool) -> Void
    ) -> Bool {
        guard overlayController == nil, recordingEngine == nil else { return false }
        beforePresent()

        var cancelled = false
        guard let controller = ImageEditLauncher.launch(
            generatedImage: image,
            source: .pin,
            keepsEditorAcrossSpaces: Defaults.pinAcrossSpaces,
            onComplete: { [weak self] finalImage in
                afterEdit(cancelled)
                self?.handleEditCompletion(finalImage)
            }
        ) else {
            afterEdit(true)
            return false
        }

        controller.onCancel = { [weak self] draft in
            cancelled = true
            self?.keepDiscardedEdit(draft)
        }
        overlayController = controller
        applyHotkeyState()
        return true
    }

    func handleQuickPinTrigger() {
        guard overlayController == nil, recordingEngine == nil else { return }
        startCapture(postCaptureAction: .quickPin)
    }

    func handleTextRecognitionTrigger() {
        guard overlayController == nil, recordingEngine == nil else { return }
        startCapture(postCaptureAction: .textRecognition)
    }

    func handleCopyImageTextTrigger() {
        guard overlayController == nil, recordingEngine == nil else { return }
        startCapture(postCaptureAction: .copyImageText)
    }

    func handleColorPickerTrigger() {
        guard overlayController == nil, recordingEngine == nil else { return }
        let focusRestorer = SourceAppFocusRestorer.captureFrontmostApplication()
        NSApp.activate(ignoringOtherApps: true)
        let didStart = ColorPickerRunner.shared.run(onFinished: {
            focusRestorer.restore()
        })
        if !didStart {
            focusRestorer.restore()
        }
    }

    private var fullScreenCaptureInFlight = false

    func handleFullScreenScreenshotTrigger() {
        guard overlayController == nil, recordingEngine == nil,
              !fullScreenCaptureInFlight else { return }
        let focusRestorer = SourceAppFocusRestorer.captureFrontmostApplication()
        let cursorPoint = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { $0.frame.contains(cursorPoint) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
        guard let screen,
              let displayID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
        else {
            ToastWindow.show(message: L10n.fullScreenScreenshotFailed)
            return
        }
        // The capture enumerates shareable content and takes the screenshot,
        // 100 to 300 ms; waiting on it here froze the run loop for that long
        // on every full-screen shot. Capture off the main thread, then open
        // the editor.
        fullScreenCaptureInFlight = true
        let rect = CGDisplayBounds(displayID)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let image = ScreenCapturer.capture(rect: rect, screen: screen)
            DispatchQueue.main.async {
                guard let self else { return }
                self.fullScreenCaptureInFlight = false
                self.finishFullScreenScreenshot(image, focusRestorer: focusRestorer)
            }
        }
    }

    private func finishFullScreenScreenshot(_ image: NSImage?, focusRestorer: SourceAppFocusRestorer) {
        guard overlayController == nil, recordingEngine == nil else { return }
        guard let image,
              let controller = ImageEditLauncher.launch(
                generatedImage: image,
                source: .fullScreen,
                onRequestFocusReturn: {
                    focusRestorer.restore()
                },
                onComplete: { [weak self] finalImage in
                    self?.handleEditCompletion(finalImage)
                }
              )
        else {
            ToastWindow.show(message: L10n.fullScreenScreenshotFailed)
            return
        }

        controller.onCancel = { [weak self] in self?.keepDiscardedEdit($0) }
        overlayController = controller
        applyHotkeyState()
    }

    func startCapture(
        postCaptureAction: OverlayWindowController.PostCaptureAction = .edit,
        triggerContext: CaptureTriggerContext? = nil,
        onFirstFramePresented: (() -> Void)? = nil
    ) {
        let context = triggerContext ?? CaptureTriggerContext(source: .programmatic)
        context.mark(.startCapture)
        guard overlayController == nil, recordingEngine == nil else {
            context.finish(.ignored)
            return
        }
        guard ensureScreenRecordingAccess() else {
            context.finish(.ignored)
            return
        }
        let focusRestorer = SourceAppFocusRestorer.captureFrontmostApplication()
        if mcpInteractive != nil { ToastWindow.dismiss() }
        overlayController = OverlayWindowController(
            // An AI request always goes through the editor, whatever the trigger.
            postCaptureAction: mcpInteractive != nil ? .edit : postCaptureAction,
            triggerContext: context,
            onFirstFramePresented: onFirstFramePresented,
            onRecordingSelection: { [weak self] rect, screen, windowImage in
                self?.beginRecording(rect: rect, screen: screen, windowImage: windowImage)
            },
            onRequestFocusReturn: {
                focusRestorer.restore()
            },
            onComplete: { [weak self] finalImage in
                self?.handleEditCompletion(finalImage)
            }
        )
        overlayController?.onCancel = { [weak self] in self?.keepDiscardedEdit($0) }
        if discardedEditDraft != nil, mcpInteractive == nil {
            overlayController?.onRestoreDiscardedEdit = { [weak self] in self?.restoreDiscardedEdit() }
        }
        if let pending = mcpInteractive {
            overlayController?.cursorChipOverride = pending.scrolling ? L10n.mcpScrollForAI : L10n.mcpFrameForAI
            overlayController?.startsScrollCapture = pending.scrolling
            mcpInteractive?.overlay = overlayController
            mcpInteractive?.generation = LatestCapture.currentGeneration
        }
        overlayController?.activate()
        applyHotkeyState()
    }

    /// Opens the normal capture overlay for an AI client. The user frames a
    /// region (and may mark it up); finishing hands the image back instead of
    /// copying it. Returns false when Clip is already capturing or recording.
    /// Clip waits: the user first goes to what the AI needs, then double-taps
    /// ⌘ (a frozen overlay would not let them switch pages). With `scrolling`,
    /// the long screenshot starts as soon as the region is framed.
    func startMCPInteractiveCapture(
        id: UUID = UUID(),
        scrolling: Bool = false,
        isWaiting: @escaping () -> Bool = { true },
        completion: @escaping (NSImage?) -> Void
    ) -> Bool {
        guard overlayController == nil, recordingEngine == nil, mcpInteractive == nil else { return false }
        mcpInteractive = MCPInteractiveRequest(
            completion: completion, generation: LatestCapture.currentGeneration, scrolling: scrolling,
            id: id, isWaiting: isWaiting
        )
        applyHotkeyState()
        let top = NSScreen.main.map { NSPoint(x: $0.visibleFrame.midX, y: $0.visibleFrame.maxY) }
        ToastWindow.show(message: scrolling ? L10n.mcpScrollArmedForAI : L10n.mcpFrameArmedForAI,
                         topAnchor: top, duration: 300)
        return true
    }

    /// The AI stopped waiting (timeout, cancelled, client gone), or MCP was
    /// turned off: an open overlay and later captures are the user's own again.
    /// With an `id`, only that request is dropped.
    func abandonMCPInteractive(id: UUID? = nil) {
        guard let pending = mcpInteractive, id == nil || id == pending.id else { return }
        pending.overlay?.cursorChipOverride = nil
        pending.overlay?.startsScrollCapture = false
        mcpInteractive = nil
        pending.completion(nil)
        applyHotkeyState()
        ToastWindow.show(message: L10n.mcpRequestEnded, duration: 2.5)
    }

    private func finishMCPInteractive(_ finalImage: NSImage?) {
        guard let pending = mcpInteractive else { return }
        mcpInteractive = nil
        if let finalImage {
            LatestCapture.record(finalImage, source: "ai")
            pending.completion(finalImage)
            ToastWindow.show(message: L10n.mcpSentToAI)
        } else if LatestCapture.currentGeneration != pending.generation,
                  let latest = LatestCapture.load(),
                  let image = NSImage(contentsOf: latest.url) {
            // Finished with Save or Pin: hand over that image too.
            pending.completion(image)
        } else {
            pending.completion(nil)
        }
    }

    private func handleEditCompletion(_ finalImage: NSImage?) {
        // Finished just as the client went away: the image is the user's.
        if overlayIsForAI, mcpInteractive?.isWaiting() == false { abandonMCPInteractive() }
        if overlayIsForAI {
            finishMCPInteractive(finalImage)
            overlayController = nil
            applyHotkeyState()
            return
        }
        if let finalImage = finalImage {
            LatestCapture.record(finalImage, source: "copy")
            let quality = Defaults.screenshotClipboardQuality
            if quality.usesLossyCompression {
                ToastWindow.show(message: L10n.screenshotQualityCompressingClipboard, duration: 600)
            }
            ImageOutputEncoder.encodeClipboardAsync(image: finalImage, quality: quality) { result in
                if quality.usesLossyCompression {
                    ToastWindow.dismiss()
                }
                switch result {
                case .failure:
                    ToastWindow.show(message: L10n.screenshotCompressionFailed, duration: 3.0)
                case .success(let output):
                    ClipboardManager.copyToClipboard(imageOutput: output)
                    ToastWindow.show()
                }
            }
        }
        overlayController = nil
        applyHotkeyState()
    }

    /// Leaving an edit drops it at once and the next trigger takes a new
    /// screenshot, as always. The dropped work stays recoverable for a while
    /// (⌘Z in the next capture, or the menu) instead of asking every time.
    private func keepDiscardedEdit(_ draft: OverlayWindowController.SuspendedEditDraft?) {
        guard let draft else { return }
        setDiscardedEdit(draft)
        ToastWindow.show(
            message: L10n.editDiscardedToast,
            on: screen(for: draft),
            action: .init(title: L10n.restoreAction) { [weak self] in self?.restoreDiscardedEdit() }
        )
    }

    private func setDiscardedEdit(_ draft: OverlayWindowController.SuspendedEditDraft?) {
        discardedEditExpiry?.cancel()
        discardedEditExpiry = nil
        discardedEditDraft = draft
        statusBarController?.canRestoreDiscardedEdit = draft != nil
        guard draft != nil else { return }
        // A draft holds a full-screen image, so it is not kept forever.
        let expiry = DispatchWorkItem { [weak self] in self?.setDiscardedEdit(nil) }
        discardedEditExpiry = expiry
        DispatchQueue.main.asyncAfter(deadline: .now() + 600, execute: expiry)
    }

    private func restoreDiscardedEdit() {
        guard overlayController == nil, recordingEngine == nil, mcpInteractive == nil,
              let draft = discardedEditDraft else { return }
        setDiscardedEdit(nil)
        resume(draft)
    }

    private func resume(_ draft: OverlayWindowController.SuspendedEditDraft) {
        let focusRestorer = SourceAppFocusRestorer.captureFrontmostApplication()
        let controller = OverlayWindowController(
            suspendedDraft: draft,
            onRecordingSelection: { [weak self] rect, screen, windowImage in
                self?.beginRecording(rect: rect, screen: screen, windowImage: windowImage)
            },
            onRequestFocusReturn: {
                focusRestorer.restore()
            },
            onComplete: { [weak self] finalImage in
                self?.handleEditCompletion(finalImage)
            }
        )
        controller.onCancel = { [weak self] in self?.keepDiscardedEdit($0) }
        overlayController = controller
        controller.activate()
        applyHotkeyState()
    }

    private func screen(for draft: OverlayWindowController.SuspendedEditDraft) -> NSScreen? {
        if let displayID = draft.screenDisplayID,
           let screen = NSScreen.screens.first(where: {
               ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID) == displayID
           }) {
            return screen
        }
        return NSScreen.screens.first(where: { $0.frame == draft.screenFrame }) ?? NSScreen.main
    }

    private func beginRecording(rect: NSRect, screen: NSScreen, windowImage: NSImage?) {
        guard recordingEngine == nil else { return }

        recordingScreenRect = rect
        recordingScreen = screen
        recordingDiscardRequested = false
        recordingShape = windowImage.flatMap(WindowShapeMask.init(windowImage:))

        let borderPanel = RecordingBorderPanel(screen: screen)
        borderPanel.setSelectionRect(rect)
        borderPanel.orderFrontRegardless()
        recordingBorderPanel = borderPanel

        let hudPanel = RecordingHUDPanel()
        hudPanel.update(elapsedSeconds: 0)
        hudPanel.positionOnScreen(relativeTo: rect, screen: screen)
        hudPanel.onStopRecording = { [weak self] in
            self?.stopRecordingAndSave()
        }
        hudPanel.onPauseRecording = { [weak self] in
            self?.recordingEngine?.pauseRecording()
        }
        hudPanel.onResumeRecording = { [weak self] in
            self?.recordingEngine?.resumeRecording()
        }
        hudPanel.onDiscardRecording = { [weak self] in
            self?.recordingDiscardRequested = true
            self?.stopRecordingAndSave()
        }
        hudPanel.orderFrontRegardless()
        recordingHUDPanel = hudPanel

        if Defaults.recordingShowsInput {
            let overlay = RecordingInputOverlay(screenRect: rect)
            overlay.show()
            recordingInputOverlay = overlay
        }

        let engine = RecordingEngine()
        engine.onProgress = { [weak self] seconds in
            self?.updateRecordingHUD(seconds: seconds)
        }
        engine.onPauseChanged = { [weak self] paused in
            self?.recordingHUDPanel?.setPaused(paused)
            self?.statusBarController?.recordingState = paused ? .paused : .recording
        }
        engine.onCompletion = { [weak self] url, error in
            self?.finishRecording(url: url, error: error)
        }
        recordingEngine = engine
        applyHotkeyState()

        let excludedWindows = [
            recordingBorderPanel.map { CGWindowID($0.windowNumber) },
            recordingHUDPanel.map { CGWindowID($0.windowNumber) },
        ].compactMap { $0 } + ToastWindow.captureExcludedWindowNumbers
        engine.startRecording(
            rect: rect,
            screen: screen,
            shape: recordingShape,
            excludeWindowNumbers: excludedWindows
        )
    }

    private func updateRecordingHUD(seconds: Int) {
        recordingHUDPanel?.update(elapsedSeconds: seconds)
        if let screen = recordingScreen, recordingHUDPanel?.userHasDragged != true {
            recordingHUDPanel?.positionOnScreen(relativeTo: recordingScreenRect, screen: screen)
        }
    }

    private func finishRecording(url: URL?, error: Error?) {
        let wasDiscarded = recordingDiscardRequested
        recordingDiscardRequested = false
        stopRecordingUI()

        if quitAfterRecording {
            if let url {
                if wasDiscarded { discardTake(url) } else { placeTake(url) }
            }
            ImageOutputEncoder.whenIdle { NSApp.reply(toApplicationShouldTerminate: true) }
            return
        }
        if wasDiscarded {
            if let url { discardTake(url) } else { ToastWindow.show(message: L10n.recordingCancelled) }
            return
        }
        guard let url else {
            let error = error ?? RecordingEngine.RecordingError.noFrames
            FileLog.write("recording failed: \(error)")
            ToastWindow.show(message: L10n.recordingFailed(error.localizedDescription), duration: 3.5)
            return
        }
        if let error {
            FileLog.write("recording interrupted: \(error)")
            Task { @MainActor in
                if await Self.isPlayable(url) {
                    self.placeTake(url, message: L10n.recordingInterrupted)
                } else {
                    try? FileManager.default.removeItem(at: url)
                    ToastWindow.show(message: L10n.recordingFailed(error.localizedDescription), duration: 3.5)
                }
            }
            return
        }

        promptToSaveRecording(tmpURL: url)
    }

    // MARK: - Keeping takes

    private func discardTake(_ url: URL) {
        pendingTake = nil
        do {
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
            ToastWindow.show(message: L10n.recordingDiscarded, duration: 2.5)
        } catch {
            try? FileManager.default.removeItem(at: url)
            ToastWindow.show(message: L10n.recordingCancelled)
        }
    }

    /// Puts a take in the recording folder as MP4 without asking anything. If
    /// that folder cannot be used it goes to Downloads, and if even that
    /// fails Finder shows it where it is. A take is never deleted here.
    private func placeTake(_ tmpURL: URL, message: ((String) -> String)? = nil) {
        pendingTake = nil
        let folders = [Defaults.recordingSaveDirectory] + FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)
        if let saved = Self.move(tmpURL, intoFirstUsable: folders) {
            let folder = saved.deletingLastPathComponent()
            let usedFallback = folder.standardizedFileURL != folders[0].standardizedFileURL
            let text = (message ?? (usedFallback ? L10n.recordingSavedElsewhere : L10n.recordingSaved(to:)))
            ToastWindow.show(message: text(SaveDestination.displayPath(folder)), action: .reveal(saved, evenIfRevealed: true))
        } else {
            ToastWindow.show(message: L10n.recordingSavedElsewhere(SaveDestination.displayPath(tmpURL)), duration: 6)
            NSWorkspace.shared.activateFileViewerSelecting([tmpURL])
        }
    }

    static func move(_ tmpURL: URL, intoFirstUsable folders: [URL]) -> URL? {
        for folder in folders {
            do {
                let name = FilenameTemplate.recordingFileName(fileExtension: tmpURL.pathExtension)
                let destination = try SaveDestination.uniqueFile(in: folder, fileName: name)
                try SaveDestination.move(tmpURL, to: destination)
                return destination
            } catch {
                FileLog.write("recording could not be saved to \(folder.path): \(error)")
            }
        }
        return nil
    }

    static func isPlayable(_ url: URL) async -> Bool {
        let asset = AVURLAsset(url: url)
        guard let duration = try? await asset.load(.duration).seconds, duration > 0,
              let tracks = try? await asset.loadTracks(withMediaType: .video) else { return false }
        return !tracks.isEmpty
    }

    /// Takes left behind by a crash, a forced quit or a power cut.
    private func recoverUnsavedRecordings() {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: FileManager.default.temporaryDirectory, includingPropertiesForKeys: nil
        )) ?? []
        let takes = files.filter {
            $0.lastPathComponent.hasPrefix(RecordingEngine.temporaryFilePrefix) && $0.pathExtension == "mp4"
                && !RecordingEngine.belongsToRunningProcess($0)
        }
        guard !takes.isEmpty else { return }
        Task { @MainActor in
            for take in takes where await Self.isPlayable(take) {
                FileLog.write("recovered recording \(take.lastPathComponent)")
                self.placeTake(take, message: L10n.recordingRecovered)
            }
        }
    }

    /// Quit from the menu or Settings. Only a running recording is worth a question.
    func requestQuit() {
        guard recordingEngine == nil || Self.confirmQuitWhileRecording() else { return }
        NSApp.terminate(nil)
    }

    static func confirmQuitWhileRecording() -> Bool {
        let alert = NSAlert()
        alert.messageText = L10n.quitConfirmTitle
        alert.informativeText = L10n.quitConfirmMessage
        alert.addButton(withTitle: L10n.quitConfirmAction)
        alert.addButton(withTitle: L10n.quitConfirmCancel).keyEquivalent = "\u{1b}"
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertFirstButtonReturn
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if let pendingTake {
            placeTake(pendingTake)
        } else if let recordingEngine {
            quitAfterRecording = true
            recordingEngine.stopRecording()
        }
        if !quitAfterRecording {
            if ImageOutputEncoder.isIdle { return .terminateNow }
            FileLog.write("quit waits for an image being saved")
            ImageOutputEncoder.whenIdle { NSApp.reply(toApplicationShouldTerminate: true) }
        }
        // Never hold up a logout for good. The next launch recovers a take, but
        // not an image, so that gets longer (a very long one encodes in ~20 s).
        DispatchQueue.main.asyncAfter(deadline: .now() + (quitAfterRecording ? 10 : 30)) {
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    private func stopRecordingUI() {
        recordingHUDPanel?.close()
        recordingHUDPanel = nil
        recordingBorderPanel?.close()
        recordingBorderPanel = nil
        recordingInputOverlay?.close()
        recordingInputOverlay = nil
        recordingEngine = nil
        recordingScreenRect = .zero
        recordingScreen = nil
        applyHotkeyState()
    }

    private func stopRecordingAndSave() {
        guard let recordingEngine else { return }
        recordingEngine.stopRecording()
    }

    private func promptToSaveRecording(tmpURL: URL) {
        pendingTake = tmpURL
        if Defaults.askSaveLocation {
            promptForRecordingSaveLocation(tmpURL: tmpURL)
            return
        }
        if let format = Defaults.recordingSavePreference.format {
            saveRecordingToConfiguredDirectory(tmpURL: tmpURL, format: format)
            return
        }

        promptToChooseRecordingFormat(tmpURL: tmpURL)
    }

    private func promptToChooseRecordingFormat(tmpURL: URL) {
        guard let format = Self.chooseRecordingFormat() else {
            discardTake(tmpURL)
            return
        }
        Defaults.recordingSaveFormat = format
        saveRecordingToConfiguredDirectory(tmpURL: tmpURL, format: format)
    }

    /// Nil only when the user chose to discard the take.
    static func chooseRecordingFormat() -> ScreenRecordingFormat? {
        var selectedFormat = Defaults.recordingSaveFormat
        let alert = NSAlert()
        alert.messageText = L10n.recordingFormatChoiceTitle
        alert.informativeText = L10n.recordingFormatChoiceMessage
        alert.alertStyle = .informational
        alert.addButton(withTitle: L10n.saveRecordingPrompt)
        alert.addButton(withTitle: L10n.recordingDiscard).hasDestructiveAction = true
        alert.accessoryView = RecordingSaveAccessoryView(initialFormat: selectedFormat) { format in
            selectedFormat = format
        }

        NSApp.activate(ignoringOtherApps: true)
        // Only the Discard button drops the take. Esc saves it, and so does
        // anything that closes this alert from outside.
        let escMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.keyCode == 53, event.window === alert.window else { return event }
            alert.buttons[0].performClick(nil)
            return nil
        }
        defer { if let escMonitor { NSEvent.removeMonitor(escMonitor) } }
        return alert.runModal() == .alertSecondButtonReturn ? nil : selectedFormat
    }

    /// Save panel for recordings. Cancelling still keeps the take in the
    /// recording folder: unlike a screenshot there is no editor to return to.
    private func promptForRecordingSaveLocation(tmpURL: URL) {
        let fixedFormat = Defaults.recordingSavePreference.format
        var format = fixedFormat ?? Defaults.recordingSaveFormat
        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.directoryURL = Defaults.recordingSaveDirectory
        panel.allowedContentTypes = [UTType(filenameExtension: format.fileExtension) ?? .data]
        panel.nameFieldStringValue = FilenameTemplate.recordingFileName(fileExtension: format.fileExtension, consumeCounters: false)
        if fixedFormat == nil {
            panel.accessoryView = RecordingSaveAccessoryView(initialFormat: format) { [weak panel] newFormat in
                format = newFormat
                panel?.allowedContentTypes = [UTType(filenameExtension: newFormat.fileExtension) ?? .data]
            }
        }

        NSApp.activate(ignoringOtherApps: true)
        let response = panel.runModal()
        if fixedFormat == nil {
            Defaults.recordingSaveFormat = format
        }
        guard response == .OK, let url = panel.url else {
            saveRecordingToConfiguredDirectory(tmpURL: tmpURL, format: format)
            return
        }
        saveRecording(tmpURL: tmpURL, destination: url, format: format)
    }

    private func saveRecordingToConfiguredDirectory(tmpURL: URL, format: ScreenRecordingFormat) {
        do {
            let filename = FilenameTemplate.recordingFileName(fileExtension: format.fileExtension)
            let destination = try SaveDestination.uniqueFile(in: Defaults.recordingSaveDirectory, fileName: filename)
            saveRecording(tmpURL: tmpURL, destination: destination, format: format)
        } catch {
            FileLog.write("recording folder unavailable: \(error)")
            placeTake(tmpURL)
        }
    }

    private func saveRecording(tmpURL: URL, destination: URL, format: ScreenRecordingFormat) {
        switch format {
        case .mp4:
            do {
                try SaveDestination.move(tmpURL, to: destination)
                pendingTake = nil
                showSavedRecording(destination)
            } catch {
                FileLog.write("recording could not be saved: \(error)")
                placeTake(tmpURL)
            }
        case .gif:
            ToastWindow.show(message: L10n.recordingExportingGIF, duration: 600)
            let gifURL = tmpURL.deletingPathExtension().appendingPathExtension("gif")
            RecordingExporter.exportGIF(from: tmpURL, to: gifURL, shape: recordingShape) { [self] result in
                ToastWindow.dismiss()
                do {
                    try result.get()
                    try SaveDestination.move(gifURL, to: destination)
                    try? FileManager.default.removeItem(at: tmpURL)
                    if pendingTake == tmpURL { pendingTake = nil }
                    showSavedRecording(destination)
                } catch {
                    FileLog.write("GIF export failed: \(error)")
                    try? FileManager.default.removeItem(at: gifURL)
                    placeTake(tmpURL)
                }
            }
        }
    }

    private func showSavedRecording(_ destination: URL) {
        let directoryPath = SaveDestination.displayPath(destination.deletingLastPathComponent())
        // Like a screenshot, the take lands on the clipboard: ⌘V pastes the file into chat apps and Finder.
        let copied = ClipboardManager.copyRecordingFile(destination)
        ToastWindow.show(message: copied ? L10n.recordingSavedAndCopied(to: directoryPath) : L10n.recordingSaved(to: directoryPath),
                         duration: copied ? 2.5 : 1.5, action: .reveal(destination))
        if Defaults.autoRevealSavedFiles {
            NSWorkspace.shared.activateFileViewerSelecting([destination])
        }
    }

    private func openSettings() {
        configuredSettingsController().showAsSettings()
    }

    /// True when Screen Recording is granted. Otherwise asks the system (which
    /// registers Clip in the Screen Recording list and prompts the first time)
    /// and opens the permissions tab, so a trigger never fails silently.
    @discardableResult
    private func ensureScreenRecordingAccess() -> Bool {
        if AppPermissions.screenRecordingGranted { return true }
        let granted = CGRequestScreenCaptureAccess()
        FileLog.write("screenRecording missing, request returned \(granted)")
        if granted { return true }
        configuredSettingsController().showAsSettings(focusingPermissions: true)
        return false
    }

    private func scheduleSettingsOpenFromReopen() {
        cancelPendingReopenSettings()

        let workItem = DispatchWorkItem { [weak self] in
            guard let self, self.overlayController == nil else { return }
            self.openSettings()
        }
        pendingReopenSettingsWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: workItem)
    }

    private func cancelPendingReopenSettings() {
        pendingReopenSettingsWorkItem?.cancel()
        pendingReopenSettingsWorkItem = nil
    }

}

private final class RecordingSaveAccessoryView: NSView {
    private static let labelTrailingInset: CGFloat = 170
    private let popup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let onFormatChanged: (ScreenRecordingFormat) -> Void

    init(initialFormat: ScreenRecordingFormat, onFormatChanged: @escaping (ScreenRecordingFormat) -> Void) {
        self.onFormatChanged = onFormatChanged
        super.init(frame: NSRect(x: 0, y: 0, width: 460, height: 32))

        let label = NSTextField(labelWithString: L10n.recordingFormatLabel)
        label.translatesAutoresizingMaskIntoConstraints = false

        popup.translatesAutoresizingMaskIntoConstraints = false
        for format in ScreenRecordingFormat.allCases {
            popup.addItem(withTitle: format.displayName)
            popup.lastItem?.representedObject = format.rawValue
        }
        popup.selectItem(withTitle: initialFormat.displayName)
        popup.target = self
        popup.action = #selector(formatDidChange)

        addSubview(label)
        addSubview(popup)

        NSLayoutConstraint.activate([
            label.trailingAnchor.constraint(equalTo: leadingAnchor, constant: Self.labelTrailingInset),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),

            popup.leadingAnchor.constraint(equalTo: label.trailingAnchor, constant: 8),
            popup.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
            popup.centerYAnchor.constraint(equalTo: centerYAnchor),
            popup.widthAnchor.constraint(greaterThanOrEqualToConstant: 140),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func formatDidChange() {
        guard let raw = popup.selectedItem?.representedObject as? String,
              let format = ScreenRecordingFormat(rawValue: raw)
        else {
            return
        }
        onFormatChanged(format)
    }
}
