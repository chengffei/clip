import AppKit

/// Another Clip that was started before this one. macOS already brings a running app forward when it is opened again,
/// but not when a copy in a different folder is opened. `Clip mcp` processes are no apps and do not count.
enum RunningCopy {
    static func earlier() -> NSRunningApplication? {
        guard let id = Bundle.main.bundleIdentifier else { return nil }
        let me = NSRunningApplication.current
        return NSRunningApplication.runningApplications(withBundleIdentifier: id).first {
            $0.processIdentifier != me.processIdentifier && !$0.isTerminated
                && isEarlier(launch: $0.launchDate, pid: $0.processIdentifier, than: me.launchDate, pid: me.processIdentifier)
        }
    }

    /// Of two started at the same moment exactly one gives way.
    static func isEarlier(launch: Date?, pid: pid_t, than other: Date?, pid otherPID: pid_t) -> Bool {
        let a = launch ?? .distantPast, b = other ?? .distantFuture
        return a == b ? pid < otherPID : a < b
    }

    /// Does what clicking its icon again would do, which opens its settings.
    static func show(_ app: NSRunningApplication, then done: @escaping () -> Void) {
        guard let url = app.bundleURL else { done(); return }
        NSWorkspace.shared.openApplication(at: url, configuration: .init()) { _, _ in DispatchQueue.main.async(execute: done) }
    }
}
