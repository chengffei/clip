import AppKit
import ApplicationServices

/// Reads a window's accessibility tree as compact text for AI clients:
/// one line per element with role, text and frame (global points, top-left
/// origin). Password fields never expose their value. Read-only.
enum WindowUIReader {
    struct ReadError: Error { let message: String }

    private static let interactiveRoles: Set<String> = [
        "AXButton", "AXCheckBox", "AXRadioButton", "AXTextField", "AXTextArea", "AXSearchField",
        "AXPopUpButton", "AXComboBox", "AXMenuButton", "AXLink", "AXSlider", "AXTab", "AXMenuItem",
        "AXDisclosureTriangle", "AXIncrementor", "AXSwitch", "AXSegmentedControl", "AXCell", "AXRow",
    ]

    static func read(windowID: CGWindowID, maxNodes: Int, textLimit: Int = 200) throws -> [String: Any] {
        guard let info = (CGWindowListCopyWindowInfo([.optionIncludingWindow], windowID) as? [[String: Any]])?.first,
              let pid = info[kCGWindowOwnerPID as String] as? pid_t else {
            throw ReadError(message: "window \(windowID) not found")
        }
        let cgBounds = (info[kCGWindowBounds as String] as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0) }
        let cgTitle = info[kCGWindowName as String] as? String
        let appName = info[kCGWindowOwnerName as String] as? String ?? ""

        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 1.0)
        let windows = (copy(app, kAXWindowsAttribute) as? [AXUIElement]) ?? []
        guard !windows.isEmpty else {
            throw ReadError(message: "\(appName) exposes no windows to Accessibility")
        }
        let window = windows.first(where: { w in
            guard let f = frame(of: w), let b = cgBounds else { return false }
            return abs(f.minX - b.minX) < 3 && abs(f.minY - b.minY) < 3
                && abs(f.width - b.width) < 3 && abs(f.height - b.height) < 3
        }) ?? windows.first(where: { (copy($0, kAXTitleAttribute) as? String) == cgTitle }) ?? windows[0]

        var lines: [String] = []
        var visited = 0
        var truncated = false
        func walk(_ element: AXUIElement, depth: Int, indent: Int) {
            guard visited < maxNodes * 4, depth < 40 else { truncated = true; return }
            visited += 1
            let role = copy(element, kAXRoleAttribute) as? String ?? ""
            let subrole = copy(element, kAXSubroleAttribute) as? String
            let text = describe(element, role: role, subrole: subrole, limit: textLimit)
            let elementFrame = frame(of: element)
            // Zero-size elements are invisible placeholders; skip them but keep their children.
            let hasArea = elementFrame.map { $0.width >= 1 && $0.height >= 1 } ?? true
            let include = hasArea && (!text.isEmpty || interactiveRoles.contains(role))
            var childIndent = indent
            if include {
                guard lines.count < maxNodes else { truncated = true; return }
                var line = String(repeating: "  ", count: indent) + role.replacingOccurrences(of: "AX", with: "")
                if !text.isEmpty { line += " \"\(text)\"" }
                if let f = elementFrame {
                    line += " [\(Int(f.minX)),\(Int(f.minY)),\(Int(f.width)),\(Int(f.height))]"
                }
                if (copy(element, kAXEnabledAttribute) as? Bool) == false { line += " disabled" }
                if (copy(element, kAXFocusedAttribute) as? Bool) == true { line += " focused" }
                lines.append(line)
                childIndent += 1
            }
            for child in (copy(element, kAXChildrenAttribute) as? [AXUIElement]) ?? [] {
                walk(child, depth: depth + 1, indent: childIndent)
                if lines.count >= maxNodes { truncated = true; return }
            }
        }
        walk(window, depth: 0, indent: 0)

        var result: [String: Any] = [
            "app": appName,
            "window_title": copy(window, kAXTitleAttribute) as? String ?? cgTitle ?? "",
            "elements": lines.count,
            "truncated": truncated,
            "format": "Role \"text\" [x,y,width,height] in global points from the top-left of the main display",
            "tree": lines.joined(separator: "\n"),
        ]
        if let f = frame(of: window) {
            result["frame"] = ["x": f.minX, "y": f.minY, "width": f.width, "height": f.height]
        }
        return result
    }

    /// Visible text of an element. Secure text fields report only that they are filled.
    static func describe(_ element: AXUIElement, role: String, subrole: String?, limit: Int = 200) -> String {
        if subrole == "AXSecureTextField" { return "(password field)" }
        var parts: [String] = []
        // Title-bar buttons carry no text, only a subrole.
        if let name = windowButtonNames[subrole ?? ""] { parts.append(name) }
        for attribute in [kAXTitleAttribute, kAXValueAttribute, kAXDescriptionAttribute, kAXPlaceholderValueAttribute] {
            guard let value = copy(element, attribute) else { continue }
            let string: String?
            if let s = value as? String { string = s }
            else if let n = value as? NSNumber, role != "AXStaticText", attribute == kAXValueAttribute,
                    ["AXCheckBox", "AXSlider", "AXRadioButton", "AXSwitch"].contains(role) { string = n.stringValue }
            else { string = nil }
            if let s = string?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty, !parts.contains(s) {
                parts.append(s)
            }
        }
        let joined = parts.joined(separator: " | ").replacingOccurrences(of: "\n", with: " ")
        guard joined.count > limit else { return joined }
        return String(joined.prefix(limit)) + "… (\(joined.count) chars; raise text_limit for more)"
    }

    static let windowButtonNames: [String: String] = [
        "AXCloseButton": "close window",
        "AXMinimizeButton": "minimize",
        "AXZoomButton": "zoom",
        "AXFullScreenButton": "full screen",
    ]

    private static func copy(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value
    }

    private static func frame(of element: AXUIElement) -> CGRect? {
        guard let p = copy(element, kAXPositionAttribute), let s = copy(element, kAXSizeAttribute),
              CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(p as! AXValue, .cgPoint, &point),
              AXValueGetValue(s as! AXValue, .cgSize, &size) else { return nil }
        return CGRect(origin: point, size: size)
    }
}
