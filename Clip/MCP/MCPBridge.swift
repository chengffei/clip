import Foundation

/// Local link between `Clip mcp` (started by an AI client over stdio) and
/// the running Clip app, which owns the Screen Recording permission. One
/// JSON request per connection over a Unix socket only this user can open.
enum MCPBridge {
    static var directoryURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Clip", isDirectory: true)
    }

    /// `CLIP_MCP_SOCKET` overrides the path, for tests.
    static var socketPath: String {
        if let override = ProcessInfo.processInfo.environment["CLIP_MCP_SOCKET"], !override.isEmpty {
            return override
        }
        return directoryURL.appendingPathComponent("mcp.sock").path
    }

    /// Where captures for AI clients are written. Cleared of files older
    /// than a day whenever the bridge starts.
    static var captureDirectoryURL: URL {
        if let override = ProcessInfo.processInfo.environment["CLIP_MCP_CAPTURE_DIR"], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Caches/Clip/mcp", isDirectory: true)
    }

    static var executablePath: String {
        Bundle.main.executablePath ?? "/Applications/Clip.app/Contents/MacOS/Clip"
    }

    /// JSON for an AI client's `mcpServers` setting.
    static var clientConfigJSON: String {
        """
        {
          "mcpServers": {
            "clip": {
              "command": "\(executablePath)",
              "args": ["mcp"]
            }
          }
        }
        """
    }

    static func makeAddress(path: String) -> sockaddr_un? {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        guard bytes.count < capacity else { return nil }
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
        return address
    }

    /// Sends one request to the running app and returns its JSON reply.
    ///
    /// The write side stays open, and "held_open" says so: the app then treats
    /// a closed connection as "the client is gone or has cancelled".
    static func send(
        _ request: [String: Any],
        timeout: TimeInterval = 30,
        cancellation: Cancellation? = nil
    ) throws -> [String: Any] {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw BridgeError.unavailable }
        defer { close(fd) }
        var tv = timeval(tv_sec: Int(timeout), tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var noSigPipe: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        guard var address = makeAddress(path: socketPath) else { throw BridgeError.unavailable }
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0 else { throw BridgeError.unavailable }
        if let cancellation {
            guard cancellation.attach(fd) else { throw BridgeError.cancelled }
        }
        defer { cancellation?.detach() }

        var request = request
        request["held_open"] = true
        var payload = try JSONSerialization.data(withJSONObject: request)
        payload.append(0x0A)
        try writeAll(fd, payload)
        let reply = try readAll(fd)
        guard let object = try JSONSerialization.jsonObject(with: reply) as? [String: Any] else {
            throw BridgeError.badReply
        }
        return object
    }

    static func writeAll(_ fd: Int32, _ data: Data) throws {
        try data.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let n = write(fd, raw.baseAddress!.advanced(by: offset), raw.count - offset)
                guard n > 0 else { throw BridgeError.io }
                offset += n
            }
        }
    }

    static func readAll(_ fd: Int32, limit: Int = 64 * 1024 * 1024) throws -> Data {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let n = read(fd, &buffer, buffer.count)
            if n == 0 { break }
            guard n > 0 else { throw BridgeError.io }
            data.append(buffer, count: n)
            guard data.count <= limit else { throw BridgeError.io }
            // A request is a single line; stop at its newline.
            if buffer[n - 1] == 0x0A, data.count > 0 { break }
        }
        return data
    }

    /// True once the other end has closed the connection.
    static func peerHasClosed(_ fd: Int32) -> Bool {
        var byte: UInt8 = 0
        let n = recv(fd, &byte, 1, MSG_PEEK | MSG_DONTWAIT)
        return n == 0 || (n < 0 && errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR)
    }

    /// Ends a request that is waiting for its reply, from another thread.
    final class Cancellation: @unchecked Sendable {
        private let lock = NSLock()
        private var fd: Int32 = -1
        private var cancelled = false

        var isCancelled: Bool { lock.withLock { cancelled } }

        fileprivate func attach(_ fd: Int32) -> Bool {
            lock.withLock {
                guard !cancelled else { return false }
                self.fd = fd
                return true
            }
        }

        /// Before the descriptor is closed, so its number is never reused here.
        fileprivate func detach() { lock.withLock { fd = -1 } }

        func cancel() {
            lock.withLock {
                cancelled = true
                if fd >= 0 { shutdown(fd, SHUT_RDWR) }
            }
        }
    }

    enum BridgeError: Error {
        case cancelled
        case unavailable
        case badReply
        case io
    }
}
