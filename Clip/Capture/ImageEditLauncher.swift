import AppKit

enum ImageEditLauncher {
    /// Hands an in-memory image (a pin or a full-screen shot) to the editor.
    static func launch(
        generatedImage image: NSImage,
        source: OverlayWindowController.PresetSource,
        keepsEditorAcrossSpaces: Bool = false,
        onRequestFocusReturn: (() -> Void)? = nil,
        onComplete: @escaping (NSImage?) -> Void
    ) -> OverlayWindowController? {
        guard image.size.width > 0, image.size.height > 0 else { return nil }
        return present(
            image,
            source: source,
            keepsEditorAcrossSpaces: keepsEditorAcrossSpaces,
            onRequestFocusReturn: onRequestFocusReturn,
            onComplete: onComplete
        )
    }

    private static func present(
        _ image: NSImage,
        source: OverlayWindowController.PresetSource,
        keepsEditorAcrossSpaces: Bool = false,
        onRequestFocusReturn: (() -> Void)?,
        onComplete: @escaping (NSImage?) -> Void
    ) -> OverlayWindowController? {
        let controller = OverlayWindowController(
            presetImage: image,
            presetSource: source,
            keepsEditorAcrossSpaces: keepsEditorAcrossSpaces,
            onRequestFocusReturn: onRequestFocusReturn,
            onComplete: onComplete
        )
        controller.activate()
        return controller
    }
}
