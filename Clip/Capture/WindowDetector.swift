import AppKit
import CoreGraphics

struct DetectedWindow: Sendable {
    private static let selectableLayers: Set<Int> = [
        Int(CGWindowLevelForKey(.normalWindow)),
        Int(CGWindowLevelForKey(.floatingWindow)),
        Int(CGWindowLevelForKey(.modalPanelWindow)),
        Int(CGWindowLevelForKey(.utilityWindow)),
        Int(CGWindowLevelForKey(.popUpMenuWindow))
    ]

    let name: String
    let windowID: CGWindowID
    let layer: Int
    /// CG coordinates (global, top-left origin). Starts as the WindowServer
    /// frame and shrinks to the visible shape once a transparent margin is known.
    var frame: CGRect
    /// The visible shape inside the WindowServer frame (points, top-left
    /// origin), set only for windows with a transparent margin.
    var contentRect: CGRect? = nil

    var usesCompositedScreenBackdrop: Bool {
        layer >= 20
    }

    var isSelectableCaptureTarget: Bool {
        // Keep real AppKit content windows and popup menus selectable while
        // excluding menu-bar chrome, insertion points, cursors, and other
        // transient WindowServer surfaces that would steal hover selection.
        Self.selectableLayers.contains(layer)
    }
}

enum WindowDetectionError: LocalizedError, Sendable {
    case invalidPrimaryScreenArea(CGFloat)
    case windowListUnavailable
    case invalidWindowListPayload

    var errorDescription: String? {
        switch self {
        case .invalidPrimaryScreenArea(let area):
            return "Invalid primary screen area for window detection: \(area)"
        case .windowListUnavailable:
            return "Core Graphics did not return a window list"
        case .invalidWindowListPayload:
            return "Core Graphics returned an unexpected window list payload"
        }
    }
}

class WindowDetector {
    private var windows: [DetectedWindow] = []

    /// Build an immutable window snapshot without touching AppKit screen state
    /// or this detector's mutable state. Safe to call from a background queue.
    static func snapshot(
        primaryScreenArea: CGFloat
    ) -> Result<[DetectedWindow], WindowDetectionError> {
        guard primaryScreenArea.isFinite, primaryScreenArea > 0 else {
            return .failure(.invalidPrimaryScreenArea(primaryScreenArea))
        }

        guard let rawInfoList = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) else {
            return .failure(.windowListUnavailable)
        }
        guard let infoList = rawInfoList as? [[String: Any]] else {
            return .failure(.invalidWindowListPayload)
        }

        let ownPID = ProcessInfo.processInfo.processIdentifier

        let detectedWindows: [DetectedWindow] = infoList.compactMap { info -> DetectedWindow? in
            guard let pid = info[kCGWindowOwnerPID as String] as? pid_t,
                  let boundsNS = info[kCGWindowBounds as String] as? NSDictionary,
                  let layer = info[kCGWindowLayer as String] as? Int,
                  layer >= 0
            else { return nil }

            // Keep this app's own menus/popups detectable so Clip can capture
            // its visible transient UI. Only screen-saver-level chrome (toasts,
            // tooltips, countdown and progress panels) is excluded.
            // The capture overlay itself is created after refresh(), so it is
            // never in this snapshot.
            if pid == ownPID && layer >= Int(CGWindowLevelForKey(.screenSaverWindow)) {
                return nil
            }

            // Skip fully transparent windows (invisible system overlays)
            if let alpha = info[kCGWindowAlpha as String] as? Double, alpha <= 0 {
                return nil
            }

            var rect = CGRect.zero
            guard CGRectMakeWithDictionaryRepresentation(boundsNS as CFDictionary, &rect) else { return nil }
            guard rect.width > 1, rect.height > 1 else { return nil }

            // For windows above normal app levels (dock, menu bar, popups, etc.),
            // skip near-full-screen ones — these are typically invisible system
            // overlays (e.g. input method backgrounds) that block real windows.
            if layer >= 20 {
                if rect.width * rect.height > primaryScreenArea * 0.8 {
                    return nil
                }
            }

            let name = info[kCGWindowOwnerName as String] as? String ?? ""
            let windowID = info[kCGWindowNumber as String] as? CGWindowID ?? 0
            let detected = DetectedWindow(name: name, windowID: windowID, layer: layer, frame: rect)

            guard detected.isSelectableCaptureTarget else { return nil }
            return detected
        }

        return .success(detectedWindows)
    }

    /// Commit a previously-created value snapshot to this detector.
    func apply(_ detectedWindows: [DetectedWindow]) {
        windows = detectedWindows
    }

    func window(withID windowID: CGWindowID) -> DetectedWindow? {
        windows.first { $0.windowID == windowID }
    }

    /// Shrink a window to its visible shape, so the highlight, the hit test and
    /// the captured region all follow what the user sees. Returns nil when the
    /// window is gone or already trimmed.
    func trimWindow(withID windowID: CGWindowID, to contentRect: CGRect) -> DetectedWindow? {
        guard let index = windows.firstIndex(where: { $0.windowID == windowID }),
              windows[index].contentRect == nil else { return nil }
        windows[index].contentRect = contentRect
        windows[index].frame = contentRect.offsetBy(
            dx: windows[index].frame.minX, dy: windows[index].frame.minY
        )
        return windows[index]
    }

    /// High-layer system surfaces (menu bar, Dock, popups) are often only a
    /// translucent foreground when captured as independent windows. Capture
    /// their already-composited screen pixels instead.
    func usesCompositedScreenBackdrop(forWindowID windowID: CGWindowID) -> Bool {
        windows.first { $0.windowID == windowID }?.usesCompositedScreenBackdrop ?? false
    }

    /// Return the topmost window whose frame contains `cgPoint`
    /// (CG coordinates: origin at top-left of primary display, y increases downward).
    func windowAt(cgPoint: CGPoint) -> DetectedWindow? {
        // CGWindowListCopyWindowInfo returns windows in front-to-back z-order,
        // so the first hit is the topmost window.
        return windows.first {
            $0.isSelectableCaptureTarget && $0.frame.contains(cgPoint)
        }
    }
}
