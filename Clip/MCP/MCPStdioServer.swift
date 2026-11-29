import Foundation

/// `Clip mcp`: a Model Context Protocol server over stdio for AI clients
/// such as Claude Code. It holds no permissions itself; every tool call is
/// forwarded to the running Clip app through `MCPBridge`.
enum MCPStdioServer {
    static let protocolVersion = "2025-06-18"

    static func run() -> Never {
        setvbuf(stdout, nil, _IOFBF, 1 << 16)
        while let line = readLine(strippingNewline: true) {
            guard !line.isEmpty,
                  let data = line.data(using: .utf8),
                  let message = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            if let reply = handle(message) {
                send(reply)
            }
        }
        exit(0)
    }

    /// Returns the JSON-RPC reply, or nil for notifications.
    static func handle(_ message: [String: Any]) -> [String: Any]? {
        let method = message["method"] as? String ?? ""
        guard let id = message["id"] else { return nil }
        let params = message["params"] as? [String: Any] ?? [:]
        switch method {
        case "initialize":
            let requested = params["protocolVersion"] as? String
            return result(id, [
                "protocolVersion": requested ?? protocolVersion,
                "capabilities": ["tools": [String: Any](), "resources": [String: Any]()],
                "serverInfo": ["name": "clip", "title": "Clip", "version": appVersion],
                "instructions": instructions,
            ])
        case "ping":
            return result(id, [String: Any]())
        case "tools/list":
            return result(id, ["tools": tools])
        case "resources/list":
            return result(id, ["resources": listResources()])
        case "resources/templates/list":
            return result(id, ["resourceTemplates": [[String: Any]]()])
        case "resources/read":
            let uri = params["uri"] as? String ?? ""
            guard let read = readResource(uri) else {
                return ["jsonrpc": "2.0", "id": id, "error": ["code": -32002, "message": "Resource not found: \(uri)"]]
            }
            return result(id, ["contents": [read]])
        case "tools/call":
            let name = params["name"] as? String ?? ""
            let arguments = params["arguments"] as? [String: Any] ?? [:]
            return result(id, callTool(name: name, arguments: arguments))
        default:
            return ["jsonrpc": "2.0", "id": id,
                    "error": ["code": -32601, "message": "Method not found: \(method)"]]
        }
    }

    static func callTool(name: String, arguments: [String: Any]) -> [String: Any] {
        guard tools.contains(where: { ($0["name"] as? String) == name }) else {
            return errorContent("Unknown tool \(name)")
        }
        let reply: [String: Any]
        do {
            reply = try MCPBridge.send(["tool": name, "arguments": arguments], timeout: timeout(for: name))
        } catch MCPBridge.BridgeError.unavailable {
            return errorContent("Clip is not running, or Settings › General › Allow AI Clients (MCP) is off.")
        } catch {
            return errorContent("Clip did not answer completely (\(error)). Try again.")
        }
        guard reply["ok"] as? Bool == true, var payload = reply["result"] as? [String: Any] else {
            return errorContent(reply["error"] as? String ?? "Clip returned an error")
        }
        var content: [[String: Any]] = []
        func takeImage(_ dict: inout [String: Any]) {
            guard let base64 = dict.removeValue(forKey: "image_base64") as? String else { return }
            let mime = dict.removeValue(forKey: "image_mime") as? String ?? "image/png"
            content.append(["type": "image", "data": base64, "mimeType": mime])
        }
        takeImage(&payload)
        for key in ["frames", "tiles"] {
            guard var items = payload[key] as? [[String: Any]] else { continue }
            for index in items.indices { takeImage(&items[index]) }
            payload[key] = items
        }
        if name == "read_window_ui", let tree = payload.removeValue(forKey: "tree") as? String {
            if let json = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys, .withoutEscapingSlashes]),
               let header = String(data: json, encoding: .utf8) {
                content.append(["type": "text", "text": header])
            }
            content.append(["type": "text", "text": tree])
            return ["content": content, "isError": false]
        }
        if name == "recognize_text", payload["lines"] == nil, let text = payload["text"] as? String {
            content.append(["type": "text", "text": text.isEmpty ? "(no text found)" : text])
        } else if let json = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys, .withoutEscapingSlashes]),
                  let text = String(data: json, encoding: .utf8) {
            content.append(["type": "text", "text": text])
        }
        return ["content": content, "isError": false]
    }

    static func timeout(for tool: String) -> TimeInterval {
        switch tool {
        case "capture_interactive": return 320
        case "capture_frames", "recognize_text": return 60
        default: return 30
        }
    }

    // MARK: - Resources (recent captures)

    static func listResources() -> [[String: Any]] {
        guard let reply = try? MCPBridge.send(["tool": "list_recent_captures"]),
              let captures = (reply["result"] as? [String: Any])?["captures"] as? [[String: Any]] else { return [] }
        return captures.compactMap { item in
            guard let uri = item["uri"] as? String else { return nil }
            let when = item["captured_at"] as? String ?? ""
            let source = item["source"] as? String ?? ""
            return ["uri": uri, "name": "Clip capture \(when)", "mimeType": "image/png",
                    "description": "Captured with Clip (\(source)) at \(when)"]
        }
    }

    static func readResource(_ uri: String) -> [String: Any]? {
        let prefix = "clip://captures/"
        guard uri.hasPrefix(prefix),
              let reply = try? MCPBridge.send(["tool": "read_capture_resource",
                                               "arguments": ["name": String(uri.dropFirst(prefix.count))]]),
              let payload = reply["result"] as? [String: Any],
              let blob = payload["blob"] as? String else { return nil }
        return ["uri": uri, "mimeType": payload["mime"] as? String ?? "image/png", "blob": blob]
    }

    // MARK: - Tool definitions

    private static let captureProperties: [String: Any] = [
        "target": [
            "type": "string",
            "enum": ["screen", "window", "region", "last_selection"],
            "description": "screen: a whole display (display_id, or the one under the pointer). window: one window by window_id, or the frontmost window. region: x, y, width, height. last_selection: the area the user last selected in Clip.",
        ],
        "display_id": ["type": "integer", "description": "Display id from list_targets, for target screen."],
        "window_id": ["type": "integer", "description": "Window id from list_targets, for target window."],
        "x": ["type": "number", "description": "Region left edge, global points from the top-left of the main display."],
        "y": ["type": "number", "description": "Region top edge, global points."],
        "width": ["type": "number", "description": "Region width in points."],
        "height": ["type": "number", "description": "Region height in points."],
        "max_side": ["type": "integer", "description": "Longest side of the returned image in pixels, 256–2560. Smaller saves context. The saved PNG is always full size."],
        "format": ["type": "string", "enum": ["jpeg", "png"], "description": "Encoding of the returned image. Default jpeg (much smaller); png for pixel-exact detail."],
        "include_image": ["type": "boolean", "description": "Set false to get only the saved path and size, with no image in the reply."],
    ]

    private static let imageOptions: [String: Any] = [
        "max_side": captureProperties["max_side"]!,
        "format": captureProperties["format"]!,
        "include_image": captureProperties["include_image"]!,
    ]

    private static let readOnly: [String: Any] = ["readOnlyHint": true, "openWorldHint": false]

    static let tools: [[String: Any]] = [
        [
            "name": "list_targets",
            "title": "List screens and windows",
            "description": "Lists displays, windows on screen front to back (id, app, title, frame, visible_percent: how much is not covered by windows in front) and the user's last selection in Clip. Coordinates are global points with the origin at the top-left of the main display.",
            "inputSchema": ["type": "object", "properties": [String: Any]()],
            "annotations": readOnly,
        ],
        [
            "name": "capture",
            "title": "Capture screenshot",
            "description": "Takes a screenshot on this Mac and returns it as an image, plus the saved PNG path (full resolution) and frame. Screen and region captures show whatever is on top and list it in windows_in_frame; window captures show that window even when it is covered. The returned image is downscaled to at most 1568 px on the long side; very tall images come back as several tiles.",
            "inputSchema": ["type": "object", "properties": captureProperties, "required": ["target"]],
            "annotations": readOnly,
        ],
        [
            "name": "recognize_text",
            "title": "Recognize text",
            "description": "Runs on-device OCR (Apple Vision, then Clip's bundled model) on an image file (image_path) or on a fresh capture described by the same arguments as capture. Returns plain text.",
            "inputSchema": [
                "type": "object",
                "properties": captureProperties.merging([
                    "image_path": ["type": "string", "description": "Path of a PNG or JPEG to read instead of capturing."],
                    "with_boxes": ["type": "boolean", "description": "Also return each line's box: pixel_box in the image (top-left origin) and, for screen captures, screen_box in global points."],
                ], uniquingKeysWith: { a, _ in a }),
            ],
            "annotations": readOnly,
        ],
        [
            "name": "get_latest_capture",
            "title": "Get the user's latest capture",
            "description": "Returns the image the user most recently finished in Clip (copied with ⌘⌘, saved or pinned), including their annotations. Use it when the user says \"look at this\" or \"the screenshot I just took\".",
            "inputSchema": ["type": "object", "properties": imageOptions.merging([
                "index": ["type": "integer", "description": "0 is the latest, 1 the one before, up to 9. See list_recent_captures."],
            ], uniquingKeysWith: { a, _ in a })],
            "annotations": readOnly,
        ],
        [
            "name": "list_recent_captures",
            "title": "List recent captures",
            "description": "Lists the user's last 10 finished captures (newest first) with time, source (copy, save, pin, ai), size and index for get_latest_capture. Also exposed as clip://captures/ resources.",
            "inputSchema": ["type": "object", "properties": [String: Any]()],
            "annotations": readOnly,
        ],
        [
            "name": "capture_interactive",
            "title": "Ask the user to frame something",
            "description": "Opens Clip's capture overlay so the user selects the region you need (and may mark it up), then returns that image. mode scrolling asks for a long screenshot: Clip asks the user to open the page and double-tap ⌘, then they frame a scrollable area and scroll it, for pages, chats or documents longer than the screen; the result comes back as tiles, top to bottom. Waits up to 3 minutes (5 for scrolling); returns an error if the user cancels. Prefer this over guessing coordinates.",
            "inputSchema": ["type": "object", "properties": imageOptions.merging([
                "mode": ["type": "string", "enum": ["region", "scrolling"], "description": "region (default): one framed area. scrolling: a long screenshot the user scrolls through."],
            ], uniquingKeysWith: { a, _ in a })],
            "annotations": readOnly,
        ],
        [
            "name": "capture_frames",
            "title": "Capture a short sequence",
            "description": "Takes 2–8 screenshots of the same target at a fixed interval, to see animations, loading or changes that one screenshot misses. Images default to 1024 px on the long side.",
            "inputSchema": ["type": "object", "properties": captureProperties.merging([
                "count": ["type": "integer", "description": "Number of frames, 2–8. Default 4."],
                "interval_ms": ["type": "integer", "description": "Milliseconds between frames, 200–2000. Default 500."],
            ], uniquingKeysWith: { a, _ in a }), "required": ["target"]],
            "annotations": readOnly,
        ],
        [
            "name": "read_window_ui",
            "title": "Read a window's interface structure",
            "description": "Lists the buttons, fields, text and other elements of a window from macOS Accessibility, one per line with role, text and frame in global points. More precise and much smaller than a screenshot for reading UI. Password fields are never read. Requires the user to turn on Settings › General › Let AI Read Window Structure.",
            "inputSchema": ["type": "object", "properties": [
                "window_id": ["type": "integer", "description": "Window id from list_targets. Defaults to the frontmost window."],
                "max_nodes": ["type": "integer", "description": "Maximum elements to return, 50–1500. Default 600."],
                "text_limit": ["type": "integer", "description": "Characters kept per element before it is cut, 50–20000. Default 200; raise it to read a long text area in full."],
            ]],
            "annotations": readOnly,
        ],
        [
            "name": "show_to_user",
            "title": "Show marked-up image to the user",
            "description": "Draws your marks on an image and pins it on the user's screen (optionally copies it). Uses image_path, or the user's latest capture. Marks use image pixel coordinates with the origin at the top-left: rect, ellipse, highlight {x,y,width,height}; arrow {x1,y1,x2,y2}; text {x,y,text}. Each may have color (#RRGGBB, default red) and label.",
            "inputSchema": ["type": "object", "properties": [
                "image_path": ["type": "string", "description": "Image to mark up. Defaults to the user's latest capture."],
                "annotations": ["type": "array", "items": ["type": "object"], "description": "Marks to draw."],
                "pin": ["type": "boolean", "description": "Pin the result on screen. Default true."],
                "copy": ["type": "boolean", "description": "Also put it on the clipboard, replacing what is there. Default false."],
            ]],
            "annotations": ["readOnlyHint": false, "destructiveHint": false, "openWorldHint": false],
        ],
    ]

    static let instructions = """
    Clip is a screenshot app on this Mac. When the user refers to a screenshot they just took, \
    call get_latest_capture. When you need a specific area, ask with capture_interactive instead \
    of guessing coordinates. Use list_targets to find displays and windows, capture to look, \
    capture_frames to watch something change, read_window_ui or recognize_text to read text, \
    and show_to_user to point things out on an image. Everything runs on device. \
    If a call says Clip is not running or MCP is off, ask the user to open Clip and turn on \
    Settings › General › Allow AI Clients (MCP).
    """

    // MARK: - Plumbing

    private static var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
    }

    private static func result(_ id: Any, _ result: [String: Any]) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id, "result": result]
    }

    private static func errorContent(_ message: String) -> [String: Any] {
        ["content": [["type": "text", "text": message]], "isError": true]
    }

    private static func send(_ object: [String: Any]) {
        guard var data = try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes]) else { return }
        data.append(0x0A)
        FileHandle.standardOutput.write(data)
    }
}
