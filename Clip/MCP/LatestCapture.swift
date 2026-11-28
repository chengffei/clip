import AppKit

/// The image the user most recently finished in Clip (copied, saved or
/// pinned), annotations included, so an AI client can ask for "the shot I
/// just took". Kept on disk only while MCP is on; turning MCP off deletes it.
enum LatestCapture {
    static var imageURL: URL { MCPBridge.captureDirectoryURL.appendingPathComponent("latest.png") }
    static var infoURL: URL { MCPBridge.captureDirectoryURL.appendingPathComponent("latest.json") }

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
                "point_width": pointSize.width, "point_height": pointSize.height,
            ]
            if let json = try? JSONSerialization.data(withJSONObject: info) {
                try? json.write(to: infoURL, options: .atomic)
            }
        }
    }

    /// Waits for pending writes, then returns the file and its metadata.
    static func load() -> (url: URL, info: [String: Any])? {
        queue.sync {}
        guard FileManager.default.fileExists(atPath: imageURL.path) else { return nil }
        let info = (try? Data(contentsOf: infoURL))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        return (imageURL, info)
    }

    static func clear() {
        queue.async {
            try? FileManager.default.removeItem(at: imageURL)
            try? FileManager.default.removeItem(at: infoURL)
        }
    }
}
