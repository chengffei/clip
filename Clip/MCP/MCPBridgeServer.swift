import AppKit
import ScreenCaptureKit

/// App side of the MCP bridge. Listens on the bridge socket while Settings ›
/// General › "Allow AI clients (MCP)" is on and answers read-only requests:
/// list screens and windows, capture, recognize text. Nothing leaves the Mac.
final class MCPBridgeServer {
    static let shared = MCPBridgeServer()

    private var listenFD: Int32 = -1
    private var acceptSource: DispatchSourceRead?
    private let workQueue = DispatchQueue(label: "com.chengffei.clip.mcp", attributes: .concurrent)

    var isRunning: Bool { listenFD >= 0 }

    func applyPreference() {
        if Defaults.mcpEnabled {
            start()
        } else {
            stop()
            LatestCapture.clear()
        }
    }

    func start() {
        guard listenFD < 0 else { return }
        let fm = FileManager.default
        try? fm.createDirectory(at: MCPBridge.directoryURL, withIntermediateDirectories: true,
                                attributes: [.posixPermissions: 0o700])
        Self.pruneOldCaptures()
        let path = MCPBridge.socketPath
        unlink(path)

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0, var address = MCPBridge.makeAddress(path: path) else {
            FileLog.write("mcp: socket failed errno=\(errno)")
            return
        }
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0, listen(fd, 8) == 0 else {
            FileLog.write("mcp: bind/listen failed errno=\(errno)")
            close(fd)
            return
        }
        chmod(path, 0o600)
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        listenFD = fd

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: workQueue)
        source.setEventHandler { [weak self] in self?.acceptPending() }
        source.setCancelHandler { close(fd) }
        source.resume()
        acceptSource = source
        FileLog.write("mcp: listening")
    }

    func stop() {
        guard listenFD >= 0 else { return }
        acceptSource?.cancel()
        acceptSource = nil
        listenFD = -1
        unlink(MCPBridge.socketPath)
        FileLog.write("mcp: stopped")
    }

    private func acceptPending() {
        while true {
            let client = accept(listenFD, nil, nil)
            guard client >= 0 else { return }
            // BSD accept() inherits O_NONBLOCK from the listening socket; a
            // non-blocking write stops at the first full buffer (8 KB) and
            // truncated every capture reply.
            _ = fcntl(client, F_SETFL, fcntl(client, F_GETFL) & ~O_NONBLOCK)
            var noSigPipe: Int32 = 1
            setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
            var tv = timeval(tv_sec: 60, tv_usec: 0)
            setsockopt(client, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
            setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
            workQueue.async { [weak self] in self?.serve(client) }
        }
    }

    private func serve(_ fd: Int32) {
        defer { close(fd) }
        let reply: [String: Any]
        do {
            let data = try MCPBridge.readAll(fd, limit: 1024 * 1024)
            guard let request = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let tool = request["tool"] as? String else {
                throw ToolError("bad request")
            }
            let args = request["arguments"] as? [String: Any] ?? [:]
            reply = ["ok": true, "result": try handle(tool: tool, args: args)]
        } catch let error as ToolError {
            reply = ["ok": false, "error": error.message]
        } catch {
            reply = ["ok": false, "error": String(describing: error)]
        }
        guard var out = try? JSONSerialization.data(withJSONObject: reply) else { return }
        out.append(0x0A)
        try? MCPBridge.writeAll(fd, out)
    }

    // MARK: - Tools

    struct ToolError: Error {
        let message: String
        init(_ message: String) { self.message = message }
    }

    private func handle(tool: String, args: [String: Any]) throws -> [String: Any] {
        switch tool {
        case "list_targets":
            return onMain { Self.listTargets() }
        case "capture":
            let capture = try captureImage(args: args)
            return try Self.describe(capture, maxSide: Self.maxSide(args, default: 1568), args: args)
        case "recognize_text":
            let capture: Capture
            if let path = args["image_path"] as? String, !path.isEmpty {
                guard let loaded = NSImage(contentsOfFile: (path as NSString).expandingTildeInPath) else {
                    throw ToolError("cannot read image at \(path)")
                }
                capture = Capture(image: loaded, frame: .null)
            } else {
                capture = try captureImage(args: args)
            }
            let result = try Self.recognize(capture.image)
            var reply: [String: Any] = ["text": result.text]
            if args["with_boxes"] as? Bool == true {
                reply["lines"] = Self.boxes(for: result, capture: capture)
            }
            return reply
        case "get_latest_capture":
            let index = min(LatestCapture.historyLimit - 1, max(0, (args["index"] as? NSNumber)?.intValue ?? 0))
            guard let latest = LatestCapture.load(index: index), let image = NSImage(contentsOf: latest.url) else {
                throw ToolError(index == 0
                    ? "no capture yet; take one with Clip (double-tap ⌘) while MCP is on"
                    : "there is no capture \(index) back; see list_recent_captures")
            }
            var reply = try Self.describe(Capture(image: image, frame: .null), maxSide: Self.maxSide(args, default: 1568), save: false, args: args)
            reply["path"] = latest.url.path
            reply.merge(latest.info) { current, _ in current }
            return reply
        case "list_recent_captures":
            return ["captures": LatestCapture.history().enumerated().map { index, entry -> [String: Any] in
                var item = entry.info
                item["index"] = index
                item["path"] = entry.url.path
                item["uri"] = "clip://captures/" + entry.url.lastPathComponent
                return item
            }]
        case "read_capture_resource":
            guard let name = args["name"] as? String,
                  let entry = LatestCapture.history().first(where: { $0.url.lastPathComponent == name }) else {
                throw ToolError("no such capture")
            }
            return ["blob": try Data(contentsOf: entry.url).base64EncodedString(), "mime": "image/png"]
        case "capture_interactive":
            let image = try Self.interactiveCapture()
            return try Self.describe(Capture(image: image, frame: .null), maxSide: Self.maxSide(args, default: 1568), args: args)
        case "capture_frames":
            let count = min(8, max(2, (args["count"] as? NSNumber)?.intValue ?? 4))
            let interval = min(2000, max(200, (args["interval_ms"] as? NSNumber)?.intValue ?? 500))
            let maxSide = Self.maxSide(args, default: 1024)
            var frames: [[String: Any]] = []
            let start = Date()
            for index in 0..<count {
                if index > 0 { Thread.sleep(forTimeInterval: Double(interval) / 1000) }
                var frame = try Self.describe(try captureImage(args: args), maxSide: maxSide, args: args)
                frame["t_ms"] = Int(Date().timeIntervalSince(start) * 1000)
                frames.append(frame)
            }
            return ["frames": frames, "interval_ms": interval]
        case "read_window_ui":
            guard Defaults.mcpReadUIEnabled else {
                throw ToolError("reading window structure is off; turn on Settings › General › Let AI Read Window Structure")
            }
            guard AXIsProcessTrusted() else { throw ToolError("Clip has no Accessibility permission") }
            let windowID = (args["window_id"] as? NSNumber).map { CGWindowID($0.uint32Value) } ?? Self.frontmostWindowID()
            guard let windowID else { throw ToolError("no window to read") }
            do {
                return try WindowUIReader.read(windowID: windowID, maxNodes: min(1500, max(50, (args["max_nodes"] as? NSNumber)?.intValue ?? 600)))
            } catch let error as WindowUIReader.ReadError {
                throw ToolError(error.message)
            }
        case "show_to_user":
            return try Self.showToUser(args: args)
        #if DEBUG
        case "echo_file_for_test":
            // Test-only: returns a file as base64 to exercise large replies.
            let data = try Data(contentsOf: URL(fileURLWithPath: args["path"] as? String ?? ""))
            return ["png_base64": data.base64EncodedString()]
        #endif
        default:
            throw ToolError("unknown tool \(tool)")
        }
    }

    private struct Capture {
        let image: NSImage
        let frame: CGRect
    }

    private func captureImage(args: [String: Any]) throws -> Capture {
        guard CGPreflightScreenCaptureAccess() else {
            throw ToolError("Clip has no Screen Recording permission")
        }
        let target = (args["target"] as? String) ?? "screen"
        switch target {
        case "screen":
            let displayID = (args["display_id"] as? NSNumber).map { CGDirectDisplayID($0.uint32Value) }
            let (screen, rect) = try onMain { () throws -> (NSScreen, CGRect) in
                let screen = displayID.flatMap(Self.screen(for:))
                    ?? NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) })
                    ?? NSScreen.screens[0]
                guard let id = Self.displayID(of: screen) else { throw ToolError("no display") }
                return (screen, CGDisplayBounds(id))
            }
            return Capture(image: try capture(rect: rect, screen: screen), frame: rect)
        case "region", "last_selection":
            let rect: CGRect
            if target == "last_selection" {
                guard let last = Defaults.lastSelectionScreenRect else {
                    throw ToolError("no last selection yet; make a selection in Clip first")
                }
                rect = onMain { Self.cgRect(fromAppKit: last) }
            } else {
                guard let x = Self.number(args["x"]), let y = Self.number(args["y"]),
                      let w = Self.number(args["width"]), let h = Self.number(args["height"]),
                      w >= 1, h >= 1 else {
                    throw ToolError("region needs x, y, width, height in points")
                }
                rect = CGRect(x: x, y: y, width: w, height: h)
            }
            let screen = try onMain { () throws -> NSScreen in
                guard let screen = Self.screen(containingCG: rect) else {
                    throw ToolError("region is not on any screen")
                }
                return screen
            }
            let bounds = Self.displayID(of: screen).map(CGDisplayBounds) ?? rect
            let clipped = rect.intersection(bounds)
            guard !clipped.isNull, clipped.width >= 1, clipped.height >= 1 else {
                throw ToolError("region is not on any screen")
            }
            return Capture(image: try capture(rect: clipped, screen: screen), frame: clipped)
        case "window":
            let windowID: CGWindowID
            if let id = args["window_id"] as? NSNumber {
                windowID = CGWindowID(id.uint32Value)
            } else if let front = Self.frontmostWindowID() {
                windowID = front
            } else {
                throw ToolError("no window to capture")
            }
            let frame = Self.windowFrame(windowID) ?? .zero
            let image = try Self.waitAsync {
                try await ScreenCapturer.captureWindowAsync(windowID: windowID, pointSize: nil)
            }
            guard let image else { throw ToolError("window \(windowID) not found") }
            return Capture(image: image, frame: frame)
        default:
            throw ToolError("target must be screen, window, region or last_selection")
        }
    }

    private func capture(rect: CGRect, screen: NSScreen) throws -> NSImage {
        guard let image = ScreenCapturer.capture(rect: rect, screen: screen) else {
            throw ToolError("capture failed")
        }
        return image
    }

    // MARK: - Helpers

    private static func describe(_ capture: Capture, maxSide: Int, save: Bool = true, args: [String: Any] = [:]) throws -> [String: Any] {
        guard let cg = capture.image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            throw ToolError("capture failed")
        }
        var reply: [String: Any] = ["pixel_width": cg.width, "pixel_height": cg.height]
        if save {
            reply["path"] = try saveCapture(cg).path
        }
        if !capture.frame.isNull {
            reply["frame"] = ["x": capture.frame.minX, "y": capture.frame.minY,
                              "width": capture.frame.width, "height": capture.frame.height]
        }
        // include_image false: path and size only, for when the client reads the file itself.
        guard args["include_image"] as? Bool ?? true else { return reply }
        let preview = downscaled(cg, maxSide: maxSide) ?? cg
        // JPEG by default: a fraction of the PNG size for the same screenshot.
        let usePNG = (args["format"] as? String)?.lowercased() == "png"
        guard let data = usePNG ? pngData(preview) : jpegData(preview) else { throw ToolError("encode failed") }
        reply["image_base64"] = data.base64EncodedString()
        reply["image_mime"] = usePNG ? "image/png" : "image/jpeg"
        return reply
    }

    private static func saveCapture(_ cg: CGImage, prefix: String = "clip") throws -> URL {
        try? FileManager.default.createDirectory(at: MCPBridge.captureDirectoryURL, withIntermediateDirectories: true)
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss-SSS"
        let url = MCPBridge.captureDirectoryURL
            .appendingPathComponent("\(prefix)-\(formatter.string(from: Date())).png")
        guard let data = pngData(cg) else { throw ToolError("encode failed") }
        try data.write(to: url)
        return url
    }

    private static func maxSide(_ args: [String: Any], default value: Int) -> Int {
        guard let requested = (args["max_side"] as? NSNumber)?.intValue else { return value }
        return min(2560, max(256, requested))
    }

    private static func recognize(_ image: NSImage) throws -> OCRResult {
        try waitAsync { @MainActor in
            try await OCRService.recognizeResult(image: image)
        }
    }

    /// Each line with its box in image pixels (top-left origin) and, for a
    /// screen capture, in global screen points too.
    private static func boxes(for result: OCRResult, capture: Capture) -> [[String: Any]] {
        guard let cg = capture.image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return [] }
        let w = CGFloat(cg.width), h = CGFloat(cg.height)
        return result.lines.map { line in
            let b = line.boundingBox
            let px = CGRect(x: b.minX * w, y: (1 - b.maxY) * h, width: b.width * w, height: b.height * h).integral
            var entry: [String: Any] = [
                "text": line.text,
                "pixel_box": ["x": px.minX, "y": px.minY, "width": px.width, "height": px.height],
            ]
            if !capture.frame.isNull, capture.frame.width > 0 {
                let f = capture.frame
                let pt = CGRect(x: f.minX + b.minX * f.width, y: f.minY + (1 - b.maxY) * f.height,
                                width: b.width * f.width, height: b.height * f.height)
                entry["screen_box"] = ["x": pt.minX.rounded(), "y": pt.minY.rounded(),
                                       "width": pt.width.rounded(), "height": pt.height.rounded()]
            }
            return entry
        }
    }

    /// Shows Clip's capture overlay and waits for the user to frame a region.
    private static func interactiveCapture() throws -> NSImage {
        let semaphore = DispatchSemaphore(value: 0)
        let box = ResultBox<NSImage?>()
        let started: Bool = DispatchQueue.main.sync {
            guard let app = NSApp.delegate as? AppDelegate else { return false }
            return app.startMCPInteractiveCapture { image in
                box.value = .success(image)
                semaphore.signal()
            }
        }
        guard started else { throw ToolError("Clip is busy with another capture or recording") }
        guard semaphore.wait(timeout: .now() + 180) == .success else {
            throw ToolError("the user did not finish within 3 minutes")
        }
        guard case .success(let image)? = box.value, let image else {
            throw ToolError("the user cancelled")
        }
        return image
    }

    /// Draws the AI's marks on an image and pins it on screen for the user.
    private static func showToUser(args: [String: Any]) throws -> [String: Any] {
        let base: NSImage
        if let path = args["image_path"] as? String, !path.isEmpty {
            guard let loaded = NSImage(contentsOfFile: (path as NSString).expandingTildeInPath) else {
                throw ToolError("cannot read image at \(path)")
            }
            base = loaded
        } else if let latest = LatestCapture.load(), let loaded = NSImage(contentsOf: latest.url) {
            if let w = latest.info["point_width"] as? Double, let h = latest.info["point_height"] as? Double, w > 0, h > 0 {
                loaded.size = NSSize(width: w, height: h)
            }
            base = loaded
        } else {
            throw ToolError("give image_path, or take a capture with Clip first")
        }
        let marks = args["annotations"] as? [[String: Any]] ?? []
        guard let rendered = AnnotationRenderer.render(base: base, marks: marks) else {
            throw ToolError("could not draw the annotations")
        }
        let url = try saveCapture(rendered, prefix: "clip-ai")
        let image = NSImage(cgImage: rendered, size: base.size)
        let pin = args["pin"] as? Bool ?? true
        let copy = args["copy"] as? Bool ?? false
        DispatchQueue.main.sync {
            if pin { PinLauncher.pin(image: image) }
            if copy { ClipboardManager.copyToClipboard(image: image) }
        }
        return ["path": url.path, "pinned": pin, "copied": copy, "annotations": marks.count]
    }

    private static func listTargets() -> [String: Any] {
        let displays: [[String: Any]] = NSScreen.screens.compactMap { screen in
            guard let id = displayID(of: screen) else { return nil }
            let b = CGDisplayBounds(id)
            return ["id": id, "name": screen.localizedName,
                    "frame": ["x": b.minX, "y": b.minY, "width": b.width, "height": b.height],
                    "scale": screen.backingScaleFactor]
        }
        var result: [String: Any] = [
            "coordinates": "global points, origin at top-left of the main display",
            "displays": displays,
            "windows": visibleWindows(),
        ]
        if let last = Defaults.lastSelectionScreenRect {
            let r = cgRect(fromAppKit: last)
            result["last_selection"] = ["x": r.minX, "y": r.minY, "width": r.width, "height": r.height]
        }
        return result
    }

    private static func visibleWindows() -> [[String: Any]] {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return [] }
        return list.compactMap { info in
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  (info[kCGWindowOwnerPID as String] as? Int32) != ownPID,
                  let id = info[kCGWindowNumber as String] as? Int,
                  let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict),
                  bounds.width >= 40, bounds.height >= 40 else { return nil }
            return [
                "id": id,
                "app": info[kCGWindowOwnerName as String] as? String ?? "",
                "title": info[kCGWindowName as String] as? String ?? "",
                "frame": ["x": bounds.minX, "y": bounds.minY, "width": bounds.width, "height": bounds.height],
            ]
        }
    }

    private static func frontmostWindowID() -> CGWindowID? {
        visibleWindows().first.flatMap { ($0["id"] as? Int).map(CGWindowID.init) }
    }

    private static func windowFrame(_ id: CGWindowID) -> CGRect? {
        guard let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]],
              let dict = list.first?[kCGWindowBounds as String] as? NSDictionary else { return nil }
        return CGRect(dictionaryRepresentation: dict)
    }

    private static func displayID(of screen: NSScreen) -> CGDirectDisplayID? {
        screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
    }

    private static func screen(for id: CGDirectDisplayID) -> NSScreen? {
        NSScreen.screens.first { displayID(of: $0) == id }
    }

    private static func screen(containingCG rect: CGRect) -> NSScreen? {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        return NSScreen.screens.first { screen in
            displayID(of: screen).map { CGDisplayBounds($0).contains(center) } ?? false
        }
    }

    /// AppKit global rect (bottom-left origin) to CG global rect (top-left).
    static func cgRect(fromAppKit rect: NSRect) -> CGRect {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        return CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    private static func number(_ value: Any?) -> CGFloat? {
        (value as? NSNumber).map { CGFloat($0.doubleValue) }
    }

    private static func jpegData(_ image: CGImage) -> Data? {
        NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.8])
    }

    private static func pngData(_ image: CGImage) -> Data? {
        NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }

    private static func downscaled(_ image: CGImage, maxSide: Int) -> CGImage? {
        let longest = max(image.width, image.height)
        guard longest > maxSide else { return image }
        let scale = Double(maxSide) / Double(longest)
        let w = max(1, Int(Double(image.width) * scale))
        let h = max(1, Int(Double(image.height) * scale))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()
    }

    private static func pruneOldCaptures() {
        let fm = FileManager.default
        let dir = MCPBridge.captureDirectoryURL
        guard let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        let cutoff = Date().addingTimeInterval(-24 * 3600)
        for file in files where file.pathExtension == "png" && file.lastPathComponent != "latest.png" {
            let date = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if let date, date < cutoff { try? fm.removeItem(at: file) }
        }
    }

    private func onMain<T>(_ body: () throws -> T) rethrows -> T {
        if Thread.isMainThread { return try body() }
        return try DispatchQueue.main.sync(execute: body)
    }

    /// Runs async work from a bridge worker thread and waits for it.
    private static func waitAsync<T>(timeout: TimeInterval = 40, _ body: @escaping @Sendable () async throws -> T) throws -> T {
        let box = ResultBox<T>()
        let semaphore = DispatchSemaphore(value: 0)
        let task = Task.detached {
            do { box.value = .success(try await body()) } catch { box.value = .failure(error) }
            semaphore.signal()
        }
        guard semaphore.wait(timeout: .now() + timeout) == .success else {
            task.cancel()
            throw ToolError("timed out")
        }
        switch box.value {
        case .success(let value): return value
        case .failure(let error): throw error
        case nil: throw ToolError("no result")
        }
    }

    private final class ResultBox<T>: @unchecked Sendable {
        var value: Result<T, Error>?
    }
}
