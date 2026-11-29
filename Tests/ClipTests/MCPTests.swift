import AppKit
import XCTest
@testable import Clip

final class MCPTests: XCTestCase {
    private var socketPath = ""

    private var captureDir = ""
    private var savedDefaults: [String: Any?] = [:]

    override func setUp() {
        super.setUp()
        captureDir = "/tmp/clip-mcp-caps-\(UInt32.random(in: 0...UInt32.max))"
        setenv("CLIP_MCP_CAPTURE_DIR", captureDir, 1)
        for key in ["mcpEnabled", "mcpReadUIEnabled"] {
            savedDefaults[key] = UserDefaults.standard.object(forKey: key)
        }
        // A short path: sun_path holds 104 bytes.
        socketPath = "/tmp/clip-mcp-test-\(UInt32.random(in: 0...UInt32.max)).sock"
        setenv("CLIP_MCP_SOCKET", socketPath, 1)
    }

    override func tearDown() {
        MCPBridgeServer.shared.stop()
        unsetenv("CLIP_MCP_SOCKET")
        unsetenv("CLIP_MCP_CAPTURE_DIR")
        try? FileManager.default.removeItem(atPath: captureDir)
        for (key, value) in savedDefaults { UserDefaults.standard.set(value ?? nil, forKey: key) }
        unlink(socketPath)
        super.tearDown()
    }

    func testInitializeAndToolsList() throws {
        let initReply = try XCTUnwrap(MCPStdioServer.handle([
            "jsonrpc": "2.0", "id": 1, "method": "initialize",
            "params": ["protocolVersion": "2025-03-26"],
        ]))
        let result = try XCTUnwrap(initReply["result"] as? [String: Any])
        XCTAssertEqual(result["protocolVersion"] as? String, "2025-03-26")
        XCTAssertNil(MCPStdioServer.handle(["jsonrpc": "2.0", "method": "notifications/initialized"]))

        let listReply = try XCTUnwrap(MCPStdioServer.handle(["jsonrpc": "2.0", "id": 2, "method": "tools/list"]))
        let tools = try XCTUnwrap((listReply["result"] as? [String: Any])?["tools"] as? [[String: Any]])
        XCTAssertEqual(tools.compactMap { $0["name"] as? String }, [
            "list_targets", "capture", "recognize_text", "get_latest_capture",
            "list_recent_captures", "capture_interactive", "capture_frames", "read_window_ui", "show_to_user",
        ])
        XCTAssertTrue(JSONSerialization.isValidJSONObject(listReply))
    }

    func testToolCallReportsWhenClipIsNotListening() {
        let result = MCPStdioServer.callTool(name: "list_targets", arguments: [:])
        XCTAssertEqual(result["isError"] as? Bool, true)
        let text = ((result["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
        XCTAssertTrue(text.contains("not running"))
    }

    func testBridgeAnswersListTargetsAndRejectsUnknownTool() throws {
        MCPBridgeServer.shared.start()
        XCTAssertTrue(MCPBridgeServer.shared.isRunning)
        let attrs = try FileManager.default.attributesOfItem(atPath: socketPath)
        XCTAssertEqual((attrs[.posixPermissions] as? NSNumber)?.intValue, 0o600)

        let done = expectation(description: "bridge")
        var listResult: [String: Any] = [:]
        var unknown: [String: Any] = [:]
        DispatchQueue.global().async {
            listResult = MCPStdioServer.callTool(name: "list_targets", arguments: [:])
            unknown = (try? MCPBridge.send(["tool": "delete_everything"])) ?? [:]
            done.fulfill()
        }
        wait(for: [done], timeout: 20)

        XCTAssertEqual(listResult["isError"] as? Bool, false)
        let text = ((listResult["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
        XCTAssertTrue(text.contains("displays"), text)
        XCTAssertEqual(unknown["ok"] as? Bool, false)
    }

    /// Replies larger than one socket buffer must arrive whole (a capture
    /// reply is megabytes of base64).
    func testBridgeDeliversLargeReplies() throws {
        let url = URL(fileURLWithPath: "/tmp/clip-mcp-big-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: url) }
        let side = 1200
        let rep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        for y in stride(from: 0, to: side, by: 3) {
            for x in stride(from: 0, to: side, by: 3) {
                rep.setColor(NSColor(red: CGFloat((x * 7 + y) % 255) / 255, green: CGFloat((x * y) % 255) / 255,
                                     blue: CGFloat(y % 255) / 255, alpha: 1), atX: x, y: y)
            }
        }
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: url)

        MCPBridgeServer.shared.start()
        let done = expectation(description: "big")
        var reply: [String: Any] = [:]
        DispatchQueue.global().async {
            reply = (try? MCPBridge.send(["tool": "echo_file_for_test", "arguments": ["path": url.path]])) ?? [:]
            done.fulfill()
        }
        wait(for: [done], timeout: 30)
        let base64 = ((reply["result"] as? [String: Any])?["png_base64"] as? String) ?? ""
        XCTAssertGreaterThan(base64.count, 20_000, "larger than one 8 KB socket buffer")
        XCTAssertNotNil(Data(base64Encoded: base64))
    }

    func testRecognizeTextFromImagePath() throws {
        let url = URL(fileURLWithPath: "/tmp/clip-mcp-ocr-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: url) }
        let size = NSSize(width: 520, height: 120)
        let rep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.white.setFill()
        NSRect(origin: .zero, size: size).fill()
        ("Clip MCP 42" as NSString).draw(at: NSPoint(x: 20, y: 30), withAttributes: [
            .font: NSFont.systemFont(ofSize: 56, weight: .semibold), .foregroundColor: NSColor.black,
        ])
        NSGraphicsContext.restoreGraphicsState()
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: url)

        MCPBridgeServer.shared.start()
        let done = expectation(description: "ocr")
        var result: [String: Any] = [:]
        DispatchQueue.global().async {
            result = MCPStdioServer.callTool(name: "recognize_text", arguments: ["image_path": url.path])
            done.fulfill()
        }
        wait(for: [done], timeout: 60)
        let text = ((result["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
        XCTAssertEqual(result["isError"] as? Bool, false, text)
        XCTAssertTrue(text.contains("42"), text)
    }

    // MARK: - Second batch of tools

    private func call(_ name: String, _ args: [String: Any] = [:], timeout: TimeInterval = 60) -> [String: Any] {
        let done = expectation(description: name)
        var result: [String: Any] = [:]
        DispatchQueue.global().async {
            result = MCPStdioServer.callTool(name: name, arguments: args)
            done.fulfill()
        }
        wait(for: [done], timeout: timeout)
        return result
    }

    private func texts(_ result: [String: Any]) -> [String] {
        ((result["content"] as? [[String: Any]]) ?? []).compactMap { $0["text"] as? String }
    }

    private func writeTextImage(_ text: String) throws -> URL {
        let url = URL(fileURLWithPath: "/tmp/clip-mcp-img-\(UUID().uuidString).png")
        let size = NSSize(width: 600, height: 160)
        let rep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.white.setFill()
        NSRect(origin: .zero, size: size).fill()
        (text as NSString).draw(at: NSPoint(x: 30, y: 50), withAttributes: [
            .font: NSFont.systemFont(ofSize: 52, weight: .semibold), .foregroundColor: NSColor.black,
        ])
        NSGraphicsContext.restoreGraphicsState()
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: url)
        return url
    }

    func testRecognizeTextWithBoxesReturnsPixelBoxes() throws {
        let url = try writeTextImage("Hello 2026")
        defer { try? FileManager.default.removeItem(at: url) }
        MCPBridgeServer.shared.start()
        let result = call("recognize_text", ["image_path": url.path, "with_boxes": true])
        XCTAssertEqual(result["isError"] as? Bool, false, texts(result).joined())
        let json = try XCTUnwrap(texts(result).first?.data(using: .utf8))
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: json) as? [String: Any])
        let lines = try XCTUnwrap(payload["lines"] as? [[String: Any]])
        let first = try XCTUnwrap(lines.first)
        let box = try XCTUnwrap(first["pixel_box"] as? [String: Any])
        let y = try XCTUnwrap((box["y"] as? NSNumber)?.doubleValue)
        let height = try XCTUnwrap((box["height"] as? NSNumber)?.doubleValue)
        // Text was drawn about 50–110 px up from the bottom of a 160 px image,
        // so its top-left box sits in the upper middle.
        XCTAssertGreaterThan(y, 10)
        XCTAssertLessThan(y + height, 150)
        XCTAssertNil(first["screen_box"], "files have no screen position")
    }

    func testLatestCaptureRoundTripsWhileMCPIsOn() throws {
        UserDefaults.standard.set(true, forKey: "mcpEnabled")
        let image = NSImage(size: NSSize(width: 40, height: 30))
        image.lockFocus(); NSColor.systemBlue.setFill(); NSRect(x: 0, y: 0, width: 40, height: 30).fill(); image.unlockFocus()
        LatestCapture.record(image, source: "copy")
        MCPBridgeServer.shared.start()
        let result = call("get_latest_capture")
        XCTAssertEqual(result["isError"] as? Bool, false, texts(result).joined())
        let content = try XCTUnwrap(result["content"] as? [[String: Any]])
        XCTAssertEqual(content.first?["type"] as? String, "image")
        XCTAssertTrue(texts(result).joined().contains("\"source\":\"copy\""))

        UserDefaults.standard.set(false, forKey: "mcpEnabled")
        let before = LatestCapture.currentGeneration
        LatestCapture.record(image, source: "copy")
        XCTAssertEqual(LatestCapture.currentGeneration, before, "nothing is kept while MCP is off")
    }

    func testReadWindowUIIsRefusedUntilEnabled() {
        UserDefaults.standard.set(false, forKey: "mcpReadUIEnabled")
        MCPBridgeServer.shared.start()
        let result = call("read_window_ui", ["window_id": 1])
        XCTAssertEqual(result["isError"] as? Bool, true)
        XCTAssertTrue(texts(result).joined().contains("Let AI Read Window Structure"))
    }

    func testShowToUserDrawsMarksWithoutPinning() throws {
        let url = try writeTextImage("Mark me")
        defer { try? FileManager.default.removeItem(at: url) }
        MCPBridgeServer.shared.start()
        let result = call("show_to_user", [
            "image_path": url.path, "pin": false,
            "annotations": [["type": "rect", "x": 100, "y": 40, "width": 200, "height": 80, "color": "#FF0000"]],
        ])
        XCTAssertEqual(result["isError"] as? Bool, false, texts(result).joined())
        let json = try XCTUnwrap(texts(result).first?.data(using: .utf8))
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: json) as? [String: Any])
        let path = try XCTUnwrap(payload["path"] as? String)
        let rep = try XCTUnwrap(NSBitmapImageRep(data: try Data(contentsOf: URL(fileURLWithPath: path))))
        // Left edge of the rectangle, halfway down: red stroke on white.
        let color = try XCTUnwrap(rep.colorAt(x: 100, y: 80)?.usingColorSpace(.sRGB))
        XCTAssertGreaterThan(color.redComponent, 0.8)
        XCTAssertLessThan(color.greenComponent, 0.3)
    }

    func testAnnotationColorParsing() {
        XCTAssertEqual(AnnotationRenderer.color("#00FF00").greenComponent, 1, accuracy: 0.01)
        XCTAssertEqual(AnnotationRenderer.color("nope"), .systemRed)
    }

    // MARK: - Third batch: history, resources, image options

    private func solid(_ color: NSColor, size: NSSize = NSSize(width: 60, height: 40)) -> NSImage {
        let image = NSImage(size: size)
        image.lockFocus(); color.setFill(); NSRect(origin: .zero, size: size).fill(); image.unlockFocus()
        return image
    }

    func testHistoryKeepsTenNewestFirstAndServesResources() throws {
        UserDefaults.standard.set(true, forKey: "mcpEnabled")
        for i in 0..<12 {
            LatestCapture.record(solid(i == 11 ? .systemRed : .systemGray), source: i == 11 ? "pin" : "copy")
            Thread.sleep(forTimeInterval: 0.005)
        }
        let history = LatestCapture.history()
        XCTAssertEqual(history.count, 10)
        XCTAssertEqual(history.first?.info["source"] as? String, "pin")

        MCPBridgeServer.shared.start()
        let resources = MCPStdioServer.listResourcesOffMain(self)
        XCTAssertEqual(resources.count, 10)
        let uri = try XCTUnwrap(resources.first?["uri"] as? String)
        XCTAssertTrue(uri.hasPrefix("clip://captures/"))
        let read = try XCTUnwrap(MCPStdioServer.readResourceOffMain(self, uri))
        XCTAssertEqual(read["mimeType"] as? String, "image/png")
        XCTAssertNotNil(Data(base64Encoded: read["blob"] as? String ?? ""))

        let older = call("get_latest_capture", ["index": 9])
        XCTAssertEqual(older["isError"] as? Bool, false, texts(older).joined())
        XCTAssertTrue(texts(older).joined().contains("\"source\":\"copy\""))
    }

    func testImagesDefaultToJPEGAndCanBeOmitted() throws {
        UserDefaults.standard.set(true, forKey: "mcpEnabled")
        LatestCapture.record(solid(.systemTeal), source: "copy")
        MCPBridgeServer.shared.start()
        let jpeg = call("get_latest_capture")
        let image = try XCTUnwrap((jpeg["content"] as? [[String: Any]])?.first)
        XCTAssertEqual(image["mimeType"] as? String, "image/jpeg")
        let png = call("get_latest_capture", ["format": "png"])
        XCTAssertEqual((png["content"] as? [[String: Any]])?.first?["mimeType"] as? String, "image/png")
        let bare = call("get_latest_capture", ["include_image": false])
        XCTAssertFalse(((bare["content"] as? [[String: Any]]) ?? []).contains { $0["type"] as? String == "image" })
    }

    func testTallImagesAreSplitIntoOverlappingTiles() {
        XCTAssertEqual(MCPBridgeServer.tileRanges(width: 1000, height: 2000), [0..<2000])
        let tiles = MCPBridgeServer.tileRanges(width: 1000, height: 9000)
        XCTAssertGreaterThan(tiles.count, 1)
        XCTAssertEqual(tiles.first?.lowerBound, 0)
        XCTAssertEqual(tiles.last?.upperBound, 9000)
        for (a, b) in zip(tiles, tiles.dropFirst()) { XCTAssertLessThan(b.lowerBound, a.upperBound) }
        XCTAssertLessThanOrEqual(MCPBridgeServer.tileRanges(width: 400, height: 200_000).count, 12)
    }

    func testLongCaptureComesBackAsSeveralImages() throws {
        UserDefaults.standard.set(true, forKey: "mcpEnabled")
        LatestCapture.record(solid(.systemTeal, size: NSSize(width: 300, height: 3000)), source: "copy")
        MCPBridgeServer.shared.start()
        let reply = call("get_latest_capture")
        let content = (reply["content"] as? [[String: Any]]) ?? []
        XCTAssertGreaterThan(content.filter { $0["type"] as? String == "image" }.count, 1)
        let text = content.last?["text"] as? String ?? ""
        XCTAssertTrue(text.contains("tiles"))
        XCTAssertFalse(text.contains("\\/"), "paths should not escape slashes")
    }

    func testTopmostSharesCountOnlyTheFrontWindow() {
        let front = MCPBridgeServer.WindowInfo(id: 1, app: "A", title: "", bounds: CGRect(x: 0, y: 0, width: 100, height: 100))
        let back = MCPBridgeServer.WindowInfo(id: 2, app: "B", title: "", bounds: CGRect(x: 0, y: 0, width: 200, height: 100))
        let shares = MCPBridgeServer.topmostShares(of: [front, back], in: CGRect(x: 0, y: 0, width: 200, height: 100))
        XCTAssertEqual(shares[0], 0.5, accuracy: 0.01)
        XCTAssertEqual(shares[1], 0.5, accuracy: 0.01)
    }
}

extension MCPStdioServer {
    /// The bridge answers on its own queue but some lookups hop to the main
    /// thread, so tests call these from a background queue.
    static func listResourcesOffMain(_ test: XCTestCase) -> [[String: Any]] {
        let done = test.expectation(description: "resources")
        var out: [[String: Any]] = []
        DispatchQueue.global().async { out = listResources(); done.fulfill() }
        test.wait(for: [done], timeout: 20)
        return out
    }

    static func readResourceOffMain(_ test: XCTestCase, _ uri: String) -> [String: Any]? {
        let done = test.expectation(description: "read")
        var out: [String: Any]?
        DispatchQueue.global().async { out = readResource(uri); done.fulfill() }
        test.wait(for: [done], timeout: 20)
        return out
    }
}
