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

    /// Requests being answered at once. Each blocks a thread, and the pool
    /// (about 64) is shared with captures, encoding and OCR.
    static let maxConnections = 16
    private let stateLock = NSLock()
    private var running = false
    private var connections = 0

    /// Readable from the worker threads: requests still in progress when MCP
    /// is turned off stop here.
    var isRunning: Bool { stateLock.withLock { running } }

    /// Called on the main thread after a client captured the screen, to show it in the menu bar.
    var onCapture: (() -> Void)?

    func applyPreference() {
        if Defaults.mcpEnabled {
            start()
        } else {
            stop()
            LatestCapture.clear()
            (NSApp.delegate as? AppDelegate)?.abandonMCPInteractive()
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
        stateLock.withLock { running = true }

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: workQueue)
        source.setEventHandler { [weak self] in self?.acceptPending() }
        source.setCancelHandler { close(fd) }
        source.resume()
        acceptSource = source
        FileLog.write("mcp: listening")
    }

    func stop() {
        guard listenFD >= 0 else { return }
        stateLock.withLock { running = false }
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
            // The request is one line, sent right after connecting.
            tv.tv_sec = 5
            setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
            let admitted = stateLock.withLock { () -> Bool in
                guard connections < Self.maxConnections else { return false }
                connections += 1
                return true
            }
            guard admitted else {
                FileLog.write("mcp: refused a connection, \(Self.maxConnections) already open")
                Self.send(["ok": false, "error": "Clip is busy with other requests. Try again in a few seconds."], to: client)
                close(client)
                continue
            }
            workQueue.async { [self] in
                serve(client)
                stateLock.withLock { connections -= 1 }
            }
        }
    }

    private func serve(_ fd: Int32) {
        defer { close(fd) }
        // The socket's 0600 mode already keeps other users out.
        var uid = uid_t.max, gid = gid_t.max
        guard getpeereid(fd, &uid, &gid) == 0, uid == geteuid() else {
            FileLog.write("mcp: refused a connection from uid \(uid)")
            return
        }
        var reply: [String: Any]
        do {
            let data = try MCPBridge.readAll(fd, limit: 1024 * 1024)
            guard let request = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let tool = request["tool"] as? String else {
                throw ToolError("bad request")
            }
            let args = request["arguments"] as? [String: Any] ?? [:]
            FileLog.write("mcp: \(Self.logLine(tool: tool, args: args)) by \(Self.clientDescription(fd))")
            reply = ["ok": true, "result": try handle(
                tool: tool, args: args,
                // Older `Clip mcp` processes close their side after asking.
                isWaiting: request["held_open"] as? Bool == true ? { !MCPBridge.peerHasClosed(fd) } : { true }
            )]
        } catch let error as ToolError {
            reply = ["ok": false, "error": error.message]
        } catch {
            reply = ["ok": false, "error": String(describing: error)]
        }
        if !isRunning { reply = ["ok": false, "error": Self.turnedOff.message] }
        Self.send(reply, to: fd)
    }

    private static func send(_ reply: [String: Any], to fd: Int32) {
        guard var out = try? JSONSerialization.data(withJSONObject: reply) else { return }
        out.append(0x0A)
        try? MCPBridge.writeAll(fd, out)
    }

    /// What was asked for, on one line. Values come from the client, so line
    /// breaks are taken out.
    static func logLine(tool: String, args: [String: Any]) -> String {
        let details = ["target", "window_id", "display_id", "mode", "image_path"].compactMap { key in
            args[key].map { "\(key)=\($0)" }
        }
        let line = ([tool] + details).joined(separator: " ")
        return String(line.components(separatedBy: .newlines).joined(separator: " ").prefix(300))
    }

    /// The connecting process and its parent: for `Clip mcp`, the parent is
    /// the AI client that started it.
    static func clientDescription(_ fd: Int32) -> String {
        var pid: pid_t = 0
        var size = socklen_t(MemoryLayout<pid_t>.size)
        guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &size) == 0, pid > 0 else { return "unknown" }
        func describe(_ pid: pid_t) -> String {
            var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
            let length = proc_pidpath(pid, &path, UInt32(path.count))
            return "\(length > 0 ? String(cString: path) : "?")[\(pid)]"
        }
        var info = proc_bsdinfo()
        let infoSize = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, infoSize) == infoSize else { return describe(pid) }
        return "\(describe(pid)) from \(describe(pid_t(info.pbi_ppid)))"
    }

    // MARK: - Tools

    struct ToolError: Error {
        let message: String
        init(_ message: String) { self.message = message }
    }

    private static let turnedOff = ToolError("MCP was turned off in Clip's settings")

    private func handle(tool: String, args: [String: Any], isWaiting: @escaping () -> Bool) throws -> [String: Any] {
        switch tool {
        case "list_targets":
            return onMain { Self.listTargets() }
        case "capture":
            let capture = try captureImage(args: args)
            return try Self.describe(capture, maxSide: Self.maxSide(args, default: 1568), args: args)
        case "recognize_text":
            let capture: Capture
            if let path = args["image_path"] as? String, !path.isEmpty {
                capture = Capture(image: try Self.loadImage(at: path), frame: .null)
            } else {
                capture = try captureImage(args: args)
            }
            let result = try Self.recognize(capture.image)
            guard args["with_boxes"] as? Bool == true, !result.lines.isEmpty,
                  let cg = capture.image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                return ["text": result.text]
            }
            return ["text": Self.boxedText(for: result, frame: capture.frame,
                                           pixelSize: CGSize(width: cg.width, height: cg.height))]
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
            let scrolling = (args["mode"] as? String) == "scrolling"
            let image = try Self.interactiveCapture(scrolling: scrolling, isWaiting: isWaiting)
            return try Self.describe(Capture(image: image, frame: .null), maxSide: Self.maxSide(args, default: 1568), args: args)
        case "capture_frames":
            let count = min(8, max(2, (args["count"] as? NSNumber)?.intValue ?? 4))
            let interval = min(2000, max(200, (args["interval_ms"] as? NSNumber)?.intValue ?? 500))
            let maxSide = Self.maxSide(args, default: 1024)
            var frames: [[String: Any]] = []
            let start = Date()
            for index in 0..<count {
                // Each frame is due at start + index × interval, so capture time does not add up.
                let due = start.addingTimeInterval(Double(index * interval) / 1000)
                let wait = due.timeIntervalSinceNow
                if wait > 0 { Thread.sleep(forTimeInterval: wait) }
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
                return try WindowUIReader.read(
                    windowID: windowID,
                    maxNodes: min(1500, max(50, (args["max_nodes"] as? NSNumber)?.intValue ?? 600)),
                    textLimit: min(20000, max(50, (args["text_limit"] as? NSNumber)?.intValue ?? 200)))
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
        /// Screen and region captures show whatever is on top; the reply then
        /// says which windows are actually in the picture.
        var showsTopmost = false
    }

    private static let maxImageFileBytes = 500 * 1_048_576

    /// An image file named by the client. Devices and pipes can block or
    /// never end, so only regular files are opened.
    private static func loadImage(at path: String) throws -> NSImage {
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath).resolvingSymlinksInPath()
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true else {
            throw ToolError("cannot read image at \(path)")
        }
        guard (values.fileSize ?? 0) <= maxImageFileBytes else {
            throw ToolError("the file at \(path) is larger than \(maxImageFileBytes / 1_048_576) MB")
        }
        guard let image = NSImage(contentsOf: url) else { throw ToolError("cannot read image at \(path)") }
        return image
    }

    private func captureImage(args: [String: Any]) throws -> Capture {
        let capture = try takeImage(args: args)
        DispatchQueue.main.async { [weak self] in self?.onCapture?() }
        return capture
    }

    private func takeImage(args: [String: Any]) throws -> Capture {
        guard isRunning else { throw Self.turnedOff }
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
                    ?? NSScreen.screens.first
                guard let screen, let id = Self.displayID(of: screen) else { throw ToolError("no display") }
                return (screen, CGDisplayBounds(id))
            }
            return Capture(image: try capture(rect: rect, screen: screen), frame: rect, showsTopmost: true)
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
            return Capture(image: try capture(rect: clipped, screen: screen), frame: clipped, showsTopmost: true)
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
            let image = try Self.retryingCapture {
                let image = try Self.waitAsync {
                    try await ScreenCapturer.captureWindowAsync(windowID: windowID, pointSize: nil)
                }
                guard let image else {
                    throw ToolError("window \(windowID) not found; it may have been closed. Call list_targets for current ids")
                }
                return image
            }
            return Capture(image: image, frame: frame)
        default:
            throw ToolError("target must be screen, window, region or last_selection")
        }
    }

    private func capture(rect: CGRect, screen: NSScreen) throws -> NSImage {
        try Self.retryingCapture {
            guard let image = ScreenCapturer.capture(rect: rect, screen: screen) else { throw CaptureFailure() }
            return image
        }
    }

    private struct CaptureFailure: LocalizedError {
        var errorDescription: String? { "no image from the system" }
    }

    /// The system refuses now and then; one more try settles that. With the
    /// display off every attempt fails (error -3811, seen 2026-12-22), so say
    /// that instead of passing on the system's wording.
    static func retryingCapture<T>(_ body: () throws -> T) throws -> T {
        do { return try body() } catch let error as ToolError { throw error } catch {
            FileLog.write("mcp: capture failed: \(error)")
        }
        if CGDisplayIsAsleep(CGMainDisplayID()) == 0 {
            Thread.sleep(forTimeInterval: 0.3)
            do { return try body() } catch let error as ToolError { throw error } catch {
                throw ToolError(failureMessage(error, displayAsleep: false, locked: sessionIsLocked))
            }
        }
        throw ToolError(failureMessage(nil, displayAsleep: true, locked: sessionIsLocked))
    }

    static func failureMessage(_ error: Error?, displayAsleep: Bool, locked: Bool) -> String {
        if displayAsleep {
            return "The Mac's display is off, so nothing can be captured. Retrying will not help until the user wakes it; carry on with work that needs no screenshot, or ask them."
        }
        if locked {
            return "The Mac is locked, so the capture failed. Retrying will not help until the user unlocks it."
        }
        return "macOS refused the capture twice (\(error?.localizedDescription ?? "unknown error")). Try again in a few seconds; if it keeps failing, ask the user to reopen Clip."
    }

    private static var sessionIsLocked: Bool {
        (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false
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
        if capture.showsTopmost, !capture.frame.isNull {
            reply["windows_in_frame"] = windowsShown(in: capture.frame)
        }
        // include_image false: path and size only, for when the client reads the file itself.
        guard args["include_image"] as? Bool ?? true else { return reply }
        // JPEG by default: a fraction of the PNG size for the same screenshot.
        let usePNG = (args["format"] as? String)?.lowercased() == "png"
        // A long screenshot shrunk to one image would be unreadable: send it in pieces.
        let tiles = tileRanges(width: cg.width, height: cg.height)
        if tiles.count > 1 {
            reply["tiles"] = try tiles.map { range -> [String: Any] in
                guard let piece = cg.cropping(to: CGRect(x: 0, y: range.lowerBound, width: cg.width, height: range.count)) else {
                    throw ToolError("capture failed")
                }
                let preview = downscaled(piece, maxSide: maxSide) ?? piece
                guard let data = usePNG ? pngData(preview) : jpegData(preview) else { throw ToolError("encode failed") }
                return ["pixel_y": range.lowerBound, "pixel_height": range.count,
                        "image_base64": data.base64EncodedString(), "image_mime": usePNG ? "image/png" : "image/jpeg"]
                    .merging(scales(of: preview, from: piece, frame: capture.frame)) { a, _ in a }
            }
            reply["note"] = "Tall image, returned top to bottom in \(tiles.count) tiles; the saved PNG is whole."
            return reply
        }
        let preview = downscaled(cg, maxSide: maxSide) ?? cg
        guard let data = usePNG ? pngData(preview) : jpegData(preview) else { throw ToolError("encode failed") }
        reply.merge(scales(of: preview, from: cg, frame: capture.frame)) { a, _ in a }
        reply["image_base64"] = data.base64EncodedString()
        reply["image_mime"] = usePNG ? "image/png" : "image/jpeg"
        return reply
    }

    /// How to turn a position in the image the client sees into file pixels
    /// (for show_to_user) and, for screen captures, global points (for capture).
    private static func scales(of preview: CGImage, from source: CGImage, frame: CGRect) -> [String: Any] {
        func rounded(_ value: Double) -> Double { (value * 10000).rounded() / 10000 }
        var info: [String: Any] = [
            "image_width": preview.width, "image_height": preview.height,
            "file_pixels_per_image_pixel": rounded(Double(source.width) / Double(preview.width)),
        ]
        if !frame.isNull, frame.width > 0 {
            info["points_per_image_pixel"] = rounded(frame.width / Double(preview.width))
        }
        return info
    }

    /// Splits images taller than 2.5× their width into pieces about 1.5× as
    /// tall as wide (at most 12), with a small overlap so no line is cut in half.
    static func tileRanges(width: Int, height: Int) -> [Range<Int>] {
        guard width > 0, height > width * 5 / 2 else { return [0..<height] }
        let overlap = min(80, width / 10)
        var tile = width * 3 / 2
        let maxTiles = 12
        if (height - overlap) / max(1, tile - overlap) + 1 > maxTiles {
            tile = (height - overlap) / maxTiles + overlap + 1
        }
        var ranges: [Range<Int>] = []
        var top = 0
        while top < height {
            let bottom = min(height, top + tile)
            ranges.append(top..<bottom)
            if bottom == height { break }
            top = bottom - overlap
        }
        return ranges
    }

    private static func saveCapture(_ cg: CGImage, prefix: String = "clip") throws -> URL {
        defer { pruneOldCaptures() }
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss-SSS"
        let url = MCPBridge.captureDirectoryURL
            .appendingPathComponent("\(prefix)-\(formatter.string(from: Date())).png")
        guard let data = pngData(cg) else { throw ToolError("encode failed") }
        guard try LatestCapture.keep(data, at: url, while: { shared.isRunning }) else { throw turnedOff }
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

    /// One "x,y,width,height text" line per recognized line. A box spelled out
    /// as JSON in two coordinate systems cost ten times the text itself.
    /// Screen captures use global points; files use their own pixels.
    static func boxedText(for result: OCRResult, frame: CGRect, pixelSize: CGSize) -> String {
        let onScreen = !frame.isNull && frame.width > 0
        let area = onScreen ? frame : CGRect(origin: .zero, size: pixelSize)
        let header = onScreen
            ? "x,y,width,height in global points, then the text"
            : "x,y,width,height in image pixels from the top-left, then the text"
        let lines = result.lines.map { line -> String in
            let b = line.boundingBox
            let box = [area.minX + b.minX * area.width, area.minY + (1 - b.maxY) * area.height,
                       b.width * area.width, b.height * area.height]
            return box.map { String(Int($0.rounded())) }.joined(separator: ",") + " " + line.text
        }
        return ([header] + lines).joined(separator: "\n")
    }

    /// Shows Clip's capture overlay and waits for the user to frame a region.
    private static func interactiveCapture(scrolling: Bool, isWaiting: @escaping () -> Bool) throws -> NSImage {
        let id = UUID()
        let semaphore = DispatchSemaphore(value: 0)
        let box = ResultBox<NSImage?>()
        let started: Bool = DispatchQueue.main.sync {
            guard let app = NSApp.delegate as? AppDelegate else { return false }
            return app.startMCPInteractiveCapture(id: id, scrolling: scrolling, isWaiting: isWaiting) { image in
                box.value = .success(image)
                semaphore.signal()
            }
        }
        guard started else { throw ToolError("Clip is busy with another capture or recording") }
        // Includes the time the user needs to get to the right page first.
        let minutes = 5
        let deadline = Date().addingTimeInterval(Double(minutes) * 60)
        while semaphore.wait(timeout: .now() + .milliseconds(300)) != .success {
            let gone = !isWaiting()
            guard gone || Date() >= deadline else { continue }
            FileLog.write("mcp: capture_interactive ended, \(gone ? "client gone or cancelled" : "timed out")")
            DispatchQueue.main.async { (NSApp.delegate as? AppDelegate)?.abandonMCPInteractive(id: id) }
            throw ToolError(gone ? "cancelled" : "the user did not finish within \(minutes) minutes")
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
            base = try loadImage(at: path)
        } else if let latest = LatestCapture.load(), let loaded = NSImage(contentsOf: latest.url) {
            if let w = latest.info["point_width"] as? Double, let h = latest.info["point_height"] as? Double, w > 0, h > 0 {
                loaded.size = NSSize(width: w, height: h)
            }
            base = loaded
        } else {
            throw ToolError("give image_path, or take a capture with Clip first")
        }
        var marks: [[String: Any]] = []
        if let given = args["annotations"], !(given is NSNull) {
            guard let list = given as? [[String: Any]] else {
                throw ToolError("annotations must be an array of objects like {\"type\":\"rect\",\"x\":10,\"y\":10,\"width\":100,\"height\":40}")
            }
            marks = list
        }
        guard let output = AnnotationRenderer.render(base: base, marks: marks) else {
            throw ToolError("could not draw the annotations")
        }
        let skipped = output.skipped.map { ["index": $0.index, "reason": $0.reason] as [String: Any] }
        guard marks.isEmpty || output.drawn > 0 else {
            let reasons = output.skipped.map { "\($0.index): \($0.reason)" }.joined(separator: "; ")
            throw ToolError("nothing shown, none of the \(marks.count) annotations could be drawn. \(reasons)")
        }
        let rendered = output.image
        let url = try saveCapture(rendered, prefix: "clip-ai")
        let image = NSImage(cgImage: rendered, size: base.size)
        let pin = args["pin"] as? Bool ?? true
        let copy = args["copy"] as? Bool ?? false
        guard shared.isRunning else { throw turnedOff }
        var pinned = false
        DispatchQueue.main.sync {
            if pin { pinned = PinLauncher.pin(image: image) }
            if copy { ClipboardManager.copyToClipboard(image: image) }
        }
        var reply: [String: Any] = ["path": url.path, "pinned": pinned, "copied": copy, "annotations": output.drawn]
        if !skipped.isEmpty { reply["skipped"] = skipped }
        return reply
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

    struct WindowInfo {
        let id: Int
        let app: String
        let title: String
        let bounds: CGRect
    }

    /// Normal app windows on screen, front to back.
    static func onScreenWindows() -> [WindowInfo] {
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
            return WindowInfo(id: id, app: info[kCGWindowOwnerName as String] as? String ?? "",
                              title: info[kCGWindowName as String] as? String ?? "", bounds: bounds)
        }
    }

    /// Share of `rect` where each window is the topmost one, from a 40 × 40
    /// sample grid. Index-aligned with `windows` (front to back).
    static func topmostShares(of windows: [WindowInfo], in rect: CGRect) -> [Double] {
        var hits = [Int](repeating: 0, count: windows.count)
        let steps = 40
        for row in 0..<steps {
            for column in 0..<steps {
                let point = CGPoint(x: rect.minX + (Double(column) + 0.5) * rect.width / Double(steps),
                                    y: rect.minY + (Double(row) + 0.5) * rect.height / Double(steps))
                if let index = windows.firstIndex(where: { $0.bounds.contains(point) }) { hits[index] += 1 }
            }
        }
        return hits.map { Double($0) / Double(steps * steps) }
    }

    private static func visibleWindows() -> [[String: Any]] {
        let windows = onScreenWindows()
        return windows.enumerated().map { index, window in
            // How much of the window is not covered by windows in front of it.
            let share = topmostShares(of: Array(windows[...index]), in: window.bounds)[index]
            let b = window.bounds
            return [
                "id": window.id,
                "app": window.app,
                "title": window.title,
                "frame": ["x": b.minX, "y": b.minY, "width": b.width, "height": b.height],
                "visible_percent": Int((share * 100).rounded()),
            ]
        }
    }

    /// Windows that actually appear in a screen or region capture, largest first.
    private static func windowsShown(in rect: CGRect) -> [[String: Any]] {
        let windows = onScreenWindows()
        let shares = topmostShares(of: windows, in: rect)
        return zip(windows, shares)
            .filter { $0.1 >= 0.02 }
            .sorted { $0.1 > $1.1 }
            .map { window, share in
                ["id": window.id, "app": window.app, "title": window.title,
                 "percent_of_frame": Int((share * 100).rounded())]
            }
    }

    private static func frontmostWindowID() -> CGWindowID? {
        onScreenWindows().first.map { CGWindowID($0.id) }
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
        // Keep a day's worth, and never more than the newest 40.
        let cutoff = Date().addingTimeInterval(-24 * 3600)
        let dated = files
            .filter { LatestCapture.isClientCapture($0.lastPathComponent) }
            .map { ($0, (try? $0.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast) }
            .sorted { $0.1 > $1.1 }
        for (index, entry) in dated.enumerated() where index >= 40 || entry.1 < cutoff {
            try? fm.removeItem(at: entry.0)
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
