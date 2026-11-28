import AppKit
import XCTest
@testable import Clip

final class MCPTests: XCTestCase {
    private var socketPath = ""

    override func setUp() {
        super.setUp()
        // A short path: sun_path holds 104 bytes.
        socketPath = "/tmp/clip-mcp-test-\(UInt32.random(in: 0...UInt32.max)).sock"
        setenv("CLIP_MCP_SOCKET", socketPath, 1)
    }

    override func tearDown() {
        MCPBridgeServer.shared.stop()
        unsetenv("CLIP_MCP_SOCKET")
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
        XCTAssertEqual(tools.compactMap { $0["name"] as? String }, ["list_targets", "capture", "recognize_text"])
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
}
