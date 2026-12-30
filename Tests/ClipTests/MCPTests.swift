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
        let lines = try XCTUnwrap(texts(result).first).components(separatedBy: "\n")
        XCTAssertTrue(lines[0].contains("image pixels"), "files have no screen position")
        let parts = try XCTUnwrap(lines.dropFirst().first).split(separator: " ", maxSplits: 1)
        XCTAssertEqual(parts.last.map(String.init), "Hello 2026")
        let box = parts[0].split(separator: ",").compactMap { Double($0) }
        XCTAssertEqual(box.count, 4)
        // Text was drawn about 50–110 px up from the bottom of a 160 px image,
        // so its top-left box sits in the upper middle.
        XCTAssertGreaterThan(box[1], 10)
        XCTAssertLessThan(box[1] + box[3], 150)
    }

    func testBoxesOfAScreenCaptureAreGlobalPoints() {
        let line = RecognizedTextLine(text: "Save", boundingBox: CGRect(x: 0.5, y: 0.25, width: 0.1, height: 0.05))
        let text = MCPBridgeServer.boxedText(for: OCRResult(lines: [line]), frame: CGRect(x: 100, y: 200, width: 400, height: 100),
                                             pixelSize: CGSize(width: 800, height: 200))
        XCTAssertEqual(text.components(separatedBy: "\n").last, "300,270,40,5 Save")
        XCTAssertTrue(text.contains("global points"))
    }

    func testRecognizeTextListsOnlyOptionsThatDoSomething() throws {
        let tool = try XCTUnwrap(MCPStdioServer.tools.first { $0["name"] as? String == "recognize_text" })
        let keys = try XCTUnwrap((tool["inputSchema"] as? [String: Any])?["properties"] as? [String: Any]).keys
        XCTAssertTrue(Set(keys).isDisjoint(with: ["include_image", "format", "max_side"]))
        XCTAssertTrue(Set(keys).isSuperset(of: ["target", "window_id", "x", "image_path", "with_boxes"]))
    }

    /// Finds a red square in the returned image, converts its position with the
    /// scale in the reply, and checks it against where the square really is.
    func testPositionsInTheReturnedImageConvertToScreenAndFile() throws {
        guard CGPreflightScreenCaptureAccess(), CGDisplayIsAsleep(CGMainDisplayID()) == 0 else { throw XCTSkip("cannot capture") }
        _ = NSApplication.shared
        let screen = NSScreen.screens[0]
        let square = NSRect(x: screen.frame.midX + 90, y: screen.frame.midY - 130, width: 80, height: 80)
        let window = NSWindow(contentRect: square, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.level = .screenSaver
        window.backgroundColor = NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
        window.hasShadow = false
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        MCPBridgeServer.shared.start()

        let displayID = try XCTUnwrap(screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)
        let reply = call("capture", ["target": "screen", "display_id": displayID, "max_side": 1000, "format": "png"])
        XCTAssertEqual(reply["isError"] as? Bool, false, texts(reply).joined())
        let info = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(try XCTUnwrap(texts(reply).last).utf8)) as? [String: Any])
        func number(_ key: String, _ dict: [String: Any]) throws -> Double { try XCTUnwrap((dict[key] as? NSNumber)?.doubleValue, key) }

        let base64 = try XCTUnwrap((reply["content"] as? [[String: Any]])?.compactMap { $0["data"] as? String }.first)
        let shown = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(Data(base64Encoded: base64))))
        XCTAssertEqual(Double(shown.pixelsWide), try number("image_width", info))
        XCTAssertEqual(Double(shown.pixelsHigh), try number("image_height", info))
        let file = try XCTUnwrap(NSBitmapImageRep(data: Data(contentsOf: URL(fileURLWithPath: try XCTUnwrap(info["path"] as? String)))))
        XCTAssertEqual(Double(file.pixelsWide), Double(shown.pixelsWide) * (try number("file_pixels_per_image_pixel", info)), accuracy: 1)

        let expected = MCPBridgeServer.cgRect(fromAppKit: square)
        let scale = try number("points_per_image_pixel", info)
        let frame = try XCTUnwrap(info["frame"] as? [String: Any])
        func isRed(_ x: Int, _ y: Int) -> Bool {
            guard let c = shown.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return false }
            return c.redComponent > 0.85 && c.greenComponent < 0.3 && c.blueComponent < 0.3
        }
        // Edges of the red run through the square's own center.
        let cx = Int((expected.midX - (try number("x", frame))) / scale), cy = Int((expected.midY - (try number("y", frame))) / scale)
        XCTAssertTrue(isRed(cx, cy), "the square is not where the scale says")
        var left = cx, top = cy
        while left > 0, isRed(left - 1, cy) { left -= 1 }
        while top > 0, isRed(cx, top - 1) { top -= 1 }
        XCTAssertEqual(Double(left) * scale + (try number("x", frame)), expected.minX, accuracy: 2 * scale)
        XCTAssertEqual(Double(top) * scale + (try number("y", frame)), expected.minY, accuracy: 2 * scale)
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

    func testShowToUserReportsMarksItCouldNotDraw() throws {
        let url = try writeTextImage("Mark me")
        defer { try? FileManager.default.removeItem(at: url) }
        MCPBridgeServer.shared.start()
        let good: [String: Any] = ["type": "arrow", "x1": 10, "y1": 10, "x2": 200, "y2": 90]
        let bad: [[String: Any]] = [
            ["type": "rect", "x": 10, "y": 10],
            ["type": "circle", "x": 10, "y": 10, "width": 20, "height": 20],
            ["type": "text", "x": 5000, "y": 10, "text": "off the edge"],
        ]
        let some = call("show_to_user", ["image_path": url.path, "pin": false, "annotations": [good] + bad])
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(texts(some)[0].utf8)) as? [String: Any])
        XCTAssertEqual(payload["annotations"] as? Int, 1)
        let skipped = try XCTUnwrap(payload["skipped"] as? [[String: Any]])
        XCTAssertEqual(skipped.compactMap { $0["index"] as? Int }, [1, 2, 3])

        let none = call("show_to_user", ["image_path": url.path, "pin": false, "annotations": bad])
        XCTAssertEqual(none["isError"] as? Bool, true)
        XCTAssertTrue(texts(none)[0].contains("600 × 160"), texts(none)[0])
        let notAList = call("show_to_user", ["image_path": url.path, "pin": false, "annotations": "rect"])
        XCTAssertEqual(notAList["isError"] as? Bool, true)
    }

    func testTurningMCPOffDeletesEveryKeptImage() throws {
        let url = try writeTextImage("Mark me")
        defer { try? FileManager.default.removeItem(at: url) }
        Defaults.mcpEnabled = true
        MCPBridgeServer.shared.applyPreference()
        LatestCapture.record(solid(.red), source: "copy")
        XCTAssertEqual(call("show_to_user", ["image_path": url.path, "pin": false])["isError"] as? Bool, false)
        LatestCapture.waitForWrites()
        XCTAssertGreaterThanOrEqual(try FileManager.default.contentsOfDirectory(atPath: captureDir).count, 4)
        Defaults.mcpEnabled = false
        MCPBridgeServer.shared.applyPreference()
        LatestCapture.waitForWrites()
        XCTAssertFalse(FileManager.default.fileExists(atPath: captureDir))
    }

    func testTurningMCPOffLeavesOtherFilesAlone() throws {
        let folder = URL(fileURLWithPath: captureDir)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("history"), withIntermediateDirectories: true)
        let kept = ["notes.txt", "holiday.png", "clip-art.png", "history/essay.json"]
        let ours = ["latest.png", "latest.json", "clip-20261229-101500-123.png", "clip-ai-20261229-101500-123.png",
                    "history/capture-20261229-101500-123.png", "history/capture-20261229-101500-123.json"]
        for name in kept + ours { try Data("x".utf8).write(to: folder.appendingPathComponent(name)) }
        LatestCapture.clear()
        LatestCapture.waitForWrites()
        for name in kept { XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path), name) }
        for name in ours { XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path), name) }
    }

    /// Connected while MCP was on, answered after it was turned off.
    func testARequestInProgressEndsWhenMCPIsTurnedOff() throws {
        let url = try writeTextImage("Mark me")
        defer { try? FileManager.default.removeItem(at: url) }
        MCPBridgeServer.shared.start()
        let fd = try connect()
        defer { close(fd) }
        Thread.sleep(forTimeInterval: 0.2)
        MCPBridgeServer.shared.stop()
        let request = try JSONSerialization.data(withJSONObject: [
            "tool": "show_to_user", "arguments": ["image_path": url.path, "pin": false]])
        try MCPBridge.writeAll(fd, request + Data([0x0A]))
        let reply = try readReply(fd)
        XCTAssertEqual(reply["ok"] as? Bool, false)
        XCTAssertTrue((reply["error"] as? String ?? "").contains("turned off"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: captureDir))
    }

    func testIdleConnectionsCannotUseUpTheThreads() throws {
        MCPBridgeServer.shared.start()
        var idle: [Int32] = []
        defer { idle.forEach { close($0) } }
        for _ in 0..<MCPBridgeServer.maxConnections {
            idle.append(try connect())
            Thread.sleep(forTimeInterval: 0.02)
        }
        Thread.sleep(forTimeInterval: 0.2)
        let extra = try connect()
        defer { close(extra) }
        XCTAssertTrue((try readReply(extra)["error"] as? String ?? "").contains("busy"))
        idle.forEach { close($0) }
        idle = []
        Thread.sleep(forTimeInterval: 0.3)
        XCTAssertEqual(call("list_targets")["isError"] as? Bool, false)
    }

    func testImagePathOpensOnlyRegularFiles() throws {
        MCPBridgeServer.shared.start()
        let link = "/tmp/clip-mcp-link-\(UUID().uuidString).png"
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: "/dev/zero")
        defer { try? FileManager.default.removeItem(atPath: link) }
        for path in ["/dev/zero", link, "/tmp", "/tmp/clip-does-not-exist.png"] {
            let result = call("recognize_text", ["image_path": path], timeout: 10)
            XCTAssertTrue(texts(result).joined().contains("cannot read image"), path)
        }
    }

    func testTheLogNamesTheToolAndTheClient() throws {
        XCTAssertEqual(MCPBridgeServer.logLine(tool: "capture", args: ["target": "window", "window_id": 7, "max_side": 900]),
                       "capture target=window window_id=7")
        XCTAssertEqual(MCPBridgeServer.logLine(tool: "a\nb", args: ["target": "x\r\ny"]), "a b target=x  y")
        var pair: [Int32] = [0, 0]
        XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair), 0)
        defer { pair.forEach { close($0) } }
        XCTAssertTrue(MCPBridgeServer.clientDescription(pair[0]).contains("[\(getpid())] from "),
                      MCPBridgeServer.clientDescription(pair[0]))
    }

    private func connect() throws -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        var address = try XCTUnwrap(MCPBridge.makeAddress(path: socketPath))
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        XCTAssertEqual(result, 0)
        return fd
    }

    private func readReply(_ fd: Int32) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: MCPBridge.readAll(fd)) as? [String: Any])
    }

    func testCaptureIsRetriedOnceAndFailuresAreExplained() throws {
        struct Refused: Error {}
        var attempts = 0
        if CGDisplayIsAsleep(CGMainDisplayID()) == 0 {
            XCTAssertEqual(try MCPBridgeServer.retryingCapture { () throws -> Int in
                attempts += 1
                if attempts == 1 { throw Refused() }
                return 7
            }, 7)
            XCTAssertEqual(attempts, 2)
        }
        attempts = 0
        XCTAssertThrowsError(try MCPBridgeServer.retryingCapture { () throws -> Int in
            attempts += 1
            throw MCPBridgeServer.ToolError("window 1 not found")
        })
        XCTAssertEqual(attempts, 1, "a clear answer is not retried")
        XCTAssertTrue(MCPBridgeServer.failureMessage(nil, displayAsleep: true, locked: true).contains("display is off"))
        XCTAssertTrue(MCPBridgeServer.failureMessage(nil, displayAsleep: false, locked: true).contains("locked"))
    }

    // MARK: - Cancelling

    /// A listener that accepts one request and never answers it.
    private func silentListener() throws -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        var address = try XCTUnwrap(MCPBridge.makeAddress(path: socketPath))
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        XCTAssertEqual(bound, 0)
        XCTAssertEqual(listen(fd, 4), 0)
        return fd
    }

    func testACancelledCallClosesItsConnectionAndGetsNoReply() throws {
        let listener = try silentListener()
        defer { close(listener) }
        var replies: [[String: Any]] = []
        let lock = NSLock()
        let collect: ([String: Any]) -> Void = { reply in lock.withLock { replies.append(reply) } }

        MCPStdioServer.receive(["id": 7, "method": "tools/call", "params": ["name": "capture_interactive"]], reply: collect)
        let client = accept(listener, nil, nil)
        XCTAssertGreaterThanOrEqual(client, 0)
        defer { close(client) }
        let request = try MCPBridge.readAll(client)
        XCTAssertTrue(String(decoding: request, as: UTF8.self).contains("held_open"))
        XCTAssertFalse(MCPBridge.peerHasClosed(client))

        // The read loop is free while the call waits.
        MCPStdioServer.receive(["id": 8, "method": "ping"], reply: collect)
        XCTAssertEqual(lock.withLock { replies.count }, 1)
        // Another request's cancellation, and "7" is not 7.
        MCPStdioServer.receive(["method": "notifications/cancelled", "params": ["requestId": "7"]], reply: collect)
        XCTAssertFalse(MCPBridge.peerHasClosed(client))

        MCPStdioServer.receive(["method": "notifications/cancelled", "params": ["requestId": 7]], reply: collect)
        let closed = expectation(for: NSPredicate { _, _ in MCPBridge.peerHasClosed(client) }, evaluatedWith: nil)
        wait(for: [closed], timeout: 5)
        Thread.sleep(forTimeInterval: 0.2)
        XCTAssertEqual(lock.withLock { replies.count }, 1, "no reply to a cancelled request")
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
        XCTAssertTrue(text.contains("file_pixels_per_image_pixel"))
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

final class RunningCopyTests: XCTestCase {
    func testTheCopyStartedFirstStays() {
        let early = Date(timeIntervalSince1970: 100), late = Date(timeIntervalSince1970: 200)
        XCTAssertTrue(RunningCopy.isEarlier(launch: early, pid: 9, than: late, pid: 1))
        XCTAssertFalse(RunningCopy.isEarlier(launch: late, pid: 1, than: early, pid: 9))
        // Started together: one of the two gives way, not both.
        XCTAssertTrue(RunningCopy.isEarlier(launch: early, pid: 1, than: early, pid: 9))
        XCTAssertFalse(RunningCopy.isEarlier(launch: early, pid: 9, than: early, pid: 1))
    }
}
