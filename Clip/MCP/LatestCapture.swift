import AppKit

/// The image the user most recently finished in Clip (copied, saved or
/// pinned), annotations included, so an AI client can ask for "the shot I
/// just took". Kept on disk only while MCP is on; turning MCP off deletes it.
enum LatestCapture {
    static var imageURL: URL { MCPBridge.captureDirectoryURL.appendingPathComponent("latest.png") }
    static var infoURL: URL { MCPBridge.captureDirectoryURL.appendingPathComponent("latest.json") }
    static var historyURL: URL { MCPBridge.captureDirectoryURL.appendingPathComponent("history", isDirectory: true) }
    static let historyLimit = 10

    private static let queue = DispatchQueue(label: "com.chengffei.clip.latest-capture")
    private static let lock = NSLock()
    private static var generation = 0

    /// Increments every time a capture is recorded; capture_interactive uses
    /// it to tell whether the user finished with save or pin.
    static var currentGeneration: Int {
        lock.lock(); defer { lock.unlock() }
        return generation
    }

    static func record(_ image: NSImage, source: String) {
        StarPromptPanel.noteFinishedCapture()
        guard Defaults.mcpEnabled,
              let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
        lock.lock(); generation += 1; lock.unlock()
        let pointSize = image.size
        queue.async {
            guard let data = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else { return }
            let fm = FileManager.default
            try? fm.createDirectory(at: MCPBridge.captureDirectoryURL, withIntermediateDirectories: true)
            try? data.write(to: imageURL, options: .atomic)
            let info: [String: Any] = [
                "source": source,
                "captured_at": ISO8601DateFormatter().string(from: Date()),
                "pixel_width": cg.width, "pixel_height": cg.height,
                "point_width": (pointSize.width * 10).rounded() / 10, "point_height": (pointSize.height * 10).rounded() / 10,
            ]
            if let json = try? JSONSerialization.data(withJSONObject: info) {
                try? json.write(to: infoURL, options: .atomic)
            }
            appendHistory(data: data, info: info)
        }
    }

    /// Keeps the last `historyLimit` captures as name-stamped PNG + JSON pairs.
    private static func appendHistory(data: Data, info: [String: Any]) {
        let fm = FileManager.default
        try? fm.createDirectory(at: historyURL, withIntermediateDirectories: true)
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss-SSS"
        let base = "capture-\(formatter.string(from: Date()))"
        try? data.write(to: historyURL.appendingPathComponent(base + ".png"), options: .atomic)
        if let json = try? JSONSerialization.data(withJSONObject: info) {
            try? json.write(to: historyURL.appendingPathComponent(base + ".json"), options: .atomic)
        }
        let entries = historyEntries()
        for old in entries.dropFirst(historyLimit) {
            try? fm.removeItem(at: old)
            try? fm.removeItem(at: old.deletingPathExtension().appendingPathExtension("json"))
        }
    }

    private static func historyEntries() -> [URL] {
        let files = (try? FileManager.default.contentsOfDirectory(at: historyURL, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "png" }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    /// Newest first.
    static func history() -> [(url: URL, info: [String: Any])] {
        queue.sync {}
        return historyEntries().map { url in
            let info = (try? Data(contentsOf: url.deletingPathExtension().appendingPathExtension("json")))
                .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
            return (url, info)
        }
    }

    static func waitForWrites() { queue.sync {} }

    /// Waits for pending writes, then returns the file and its metadata.
    static func load(index: Int = 0) -> (url: URL, info: [String: Any])? {
        if index > 0 {
            let entries = history()
            return index < entries.count ? entries[index] : nil
        }
        queue.sync {}
        guard FileManager.default.fileExists(atPath: imageURL.path) else { return nil }
        let info = (try? Data(contentsOf: infoURL))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        return (imageURL, info)
    }

    /// Writes a capture an AI client took, unless `allowed` says no. Runs on
    /// the queue `clear()` uses, so nothing lands in the folder after it.
    static func keep(_ data: Data, at url: URL, while allowed: () -> Bool) throws -> Bool {
        try queue.sync {
            guard allowed() else { return false }
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
            return true
        }
    }

    /// Names given to captures taken by AI clients: clip-20261229-101500-123.png.
    static func isClientCapture(_ name: String) -> Bool {
        name.range(of: #"^clip(-ai)?-\d{8}-\d{6}-\d{3}\.png$"#, options: .regularExpression) != nil
    }

    /// Deletes everything kept for AI clients: this history and the captures
    /// they took themselves. Only files Clip names itself, and the folders
    /// once empty: CLIP_MCP_CAPTURE_DIR can point at any folder.
    static func clear() {
        let folder = MCPBridge.captureDirectoryURL, history = historyURL
        queue.async {
            let fm = FileManager.default
            func remove(in directory: URL, where isOurs: (String) -> Bool) {
                for name in (try? fm.contentsOfDirectory(atPath: directory.path)) ?? [] where isOurs(name) {
                    try? fm.removeItem(at: directory.appendingPathComponent(name))
                }
                rmdir(directory.path)
            }
            remove(in: history) {
                $0.range(of: #"^capture-\d{8}-\d{6}-\d{3}\.(png|json)$"#, options: .regularExpression) != nil
            }
            remove(in: folder) { $0 == "latest.png" || $0 == "latest.json" || isClientCapture($0) }
        }
    }
}
