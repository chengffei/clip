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
                "capabilities": ["tools": [String: Any]()],
                "serverInfo": ["name": "clip", "title": "Clip", "version": appVersion],
                "instructions": instructions,
            ])
        case "ping":
            return result(id, [String: Any]())
        case "tools/list":
            return result(id, ["tools": tools])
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
            reply = try MCPBridge.send(["tool": name, "arguments": arguments])
        } catch MCPBridge.BridgeError.unavailable {
            return errorContent("Clip is not running, or Settings › General › Allow AI Clients (MCP) is off.")
        } catch {
            return errorContent("Clip did not answer completely (\(error)). Try again.")
        }
        guard reply["ok"] as? Bool == true, var payload = reply["result"] as? [String: Any] else {
            return errorContent(reply["error"] as? String ?? "Clip returned an error")
        }
        var content: [[String: Any]] = []
        if let base64 = payload.removeValue(forKey: "png_base64") as? String {
            content.append(["type": "image", "data": base64, "mimeType": "image/png"])
        }
        if name == "recognize_text", let text = payload["text"] as? String {
            content.append(["type": "text", "text": text.isEmpty ? "(no text found)" : text])
        } else if let json = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]),
                  let text = String(data: json, encoding: .utf8) {
            content.append(["type": "text", "text": text])
        }
        return ["content": content, "isError": false]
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
    ]

    static let tools: [[String: Any]] = [
        [
            "name": "list_targets",
            "title": "List screens and windows",
            "description": "Lists displays, visible windows (id, app, title, frame) and the user's last selection in Clip. Coordinates are global points with the origin at the top-left of the main display.",
            "inputSchema": ["type": "object", "properties": [String: Any]()],
            "annotations": ["readOnlyHint": true, "openWorldHint": false],
        ],
        [
            "name": "capture",
            "title": "Capture screenshot",
            "description": "Takes a screenshot on this Mac and returns it as an image, plus the saved PNG path (full resolution) and frame. The returned image is downscaled to at most 1568 px on the long side.",
            "inputSchema": ["type": "object", "properties": captureProperties, "required": ["target"]],
            "annotations": ["readOnlyHint": true, "openWorldHint": false],
        ],
        [
            "name": "recognize_text",
            "title": "Recognize text",
            "description": "Runs on-device OCR (Apple Vision, then Clip's bundled model) on an image file (image_path) or on a fresh capture described by the same arguments as capture. Returns plain text.",
            "inputSchema": [
                "type": "object",
                "properties": captureProperties.merging(
                    ["image_path": ["type": "string", "description": "Path of a PNG or JPEG to read instead of capturing."]],
                    uniquingKeysWith: { a, _ in a }
                ),
            ],
            "annotations": ["readOnlyHint": true, "openWorldHint": false],
        ],
    ]

    static let instructions = """
    Clip is a screenshot app on this Mac. Use list_targets to find displays and windows, \
    capture to look at the screen, and recognize_text to read text. Everything runs on device. \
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
        guard var data = try? JSONSerialization.data(withJSONObject: object) else { return }
        data.append(0x0A)
        FileHandle.standardOutput.write(data)
    }
}
