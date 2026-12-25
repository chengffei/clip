import Foundation

enum SaveDestination {
    static func displayPath(_ url: URL) -> String {
        let path = url.standardizedFileURL.path
        let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true).standardizedFileURL.path
        if path == home {
            return "~"
        }
        if path.hasPrefix(home + "/") {
            return "~" + String(path.dropFirst(home.count))
        }
        return path
    }

    /// Moves `source` to `destination`. A file already there is replaced only
    /// once the new one is complete next to it, so a full disk loses neither.
    static func move(_ source: URL, to destination: URL) throws {
        let files = FileManager.default
        try files.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard files.fileExists(atPath: destination.path) else {
            try files.moveItem(at: source, to: destination)
            return
        }
        let staged = destination.deletingLastPathComponent()
            .appendingPathComponent(".clip-\(UUID().uuidString).\(destination.pathExtension)")
        do {
            try files.copyItem(at: source, to: staged)
            _ = try files.replaceItemAt(destination, withItemAt: staged)
        } catch {
            try? files.removeItem(at: staged)
            throw error
        }
        try? files.removeItem(at: source)
    }

    static func uniqueFile(in directory: URL, fileName: String) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let original = directory.appendingPathComponent(fileName, isDirectory: false)
        guard FileManager.default.fileExists(atPath: original.path) else {
            return original
        }

        let nameParts = splitFileName(fileName)
        let rawBase = nameParts.base
        let fileExtension = nameParts.fileExtension
        let base = rawBase.isEmpty ? "clip" : rawBase

        for index in 2...999 {
            let candidateName: String
            if fileExtension.isEmpty {
                candidateName = "\(base) \(index)"
            } else {
                candidateName = "\(base) \(index).\(fileExtension)"
            }

            let candidate = directory.appendingPathComponent(candidateName, isDirectory: false)
            if !FileManager.default.fileExists(atPath: candidate.path) {
                return candidate
            }
        }

        let token = UUID().uuidString.prefix(8).lowercased()
        let fallbackName: String
        if fileExtension.isEmpty {
            fallbackName = "\(base)-\(token)"
        } else {
            fallbackName = "\(base)-\(token).\(fileExtension)"
        }
        return directory.appendingPathComponent(fallbackName, isDirectory: false)
    }

    private static func splitFileName(_ fileName: String) -> (base: String, fileExtension: String) {
        let compressedSuffix = ".compressed.png"
        if fileName.lowercased().hasSuffix(compressedSuffix) {
            let end = fileName.index(fileName.endIndex, offsetBy: -compressedSuffix.count)
            return (String(fileName[..<end]), "compressed.png")
        }

        let nsName = fileName as NSString
        return (nsName.deletingPathExtension, nsName.pathExtension)
    }
}
