import AppKit
import XCTest
@testable import Clip

/// What Clip holds while idle, and what a trigger costs when it is let go
/// (2026-12-26). CLIP_IDLE_BENCH=surfaces|ocr|ocr-pp; one mode per process, release.
final class IdleMemoryBench: XCTestCase {
    static func footprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        _ = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return Double(info.phys_footprint) / 1_048_576
    }

    private final class Probe: NSView {
        var image: CGImage?
        var onFrame: (() -> Void)?
        private var link: CADisplayLink?
        override func draw(_ dirtyRect: NSRect) {
            if let image { NSGraphicsContext.current?.cgContext.draw(image, in: bounds) }
            guard link == nil else { return }
            let link = displayLink(target: self, selector: #selector(tick))
            self.link = link
            link.add(to: .main, forMode: .common)
        }
        @objc private func tick() { link?.invalidate(); onFrame?(); onFrame = nil }
    }

    @MainActor
    private func spin(_ seconds: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

    @MainActor
    private func present(_ panels: [(OverlayPanel, NSScreen, CGImage?)]) -> Double {
        let start = CACurrentMediaTime()
        var left = panels.count, end = start
        for (panel, screen, image) in panels {
            let view = Probe(frame: NSRect(origin: .zero, size: screen.frame.size))
            view.image = image
            view.onFrame = { left -= 1; end = CACurrentMediaTime() }
            panel.contentView = view
            panel.orderFrontRegardless()
        }
        while left > 0, CACurrentMediaTime() - start < 2 { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.002)) }
        return (end - start) * 1000
    }

    @MainActor
    func testSurfaces() throws {
        guard ProcessInfo.processInfo.environment["CLIP_IDLE_BENCH"] == "surfaces" else { return }
        _ = NSApplication.shared
        let screens = NSScreen.screens
        for s in screens { print("BENCH screen \(s.frame.size) x\(s.backingScaleFactor) depth=\(s.depth.rawValue) edr=\(s.maximumPotentialExtendedDynamicRangeColorComponentValue)") }
        let images = screens.map { s -> CGImage? in
            let id = s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as! CGDirectDisplayID
            return ScreenCapturer.capture(rect: CGDisplayBounds(id), screen: s, timeout: 3)?.cgImagePreservingBacking()
        }
        func stats(_ v: [Double]) -> String { let s = v.sorted(); return String(format: "p50=%.1f p90=%.1f max=%.1f", s[s.count / 2], s[s.count * 9 / 10], s.last!) }
        spin(0.5)
        let base = Self.footprintMB()
        let pool = OverlayPanelPool(idleLifetime: 0.6)
        func capture() -> Double {
            autoreleasepool {
                let start = CACurrentMediaTime()
                let panels = screens.map { pool.lease(for: $0) }
                let made = (CACurrentMediaTime() - start) * 1000
                let shown = present(screens.indices.map { (panels[$0], screens[$0], images[$0]) })
                for (panel, screen) in zip(panels, screens) {
                    _ = pool.markSurfacePresented(panel, for: screen, presentationToken: panel.surfacePresentationToken)
                    pool.recycle(panel)
                }
                return made + shown
            }
        }
        for cycle in 1...4 {
            autoreleasepool { pool.prewarm(screens: screens) }
            spin(0.4)
            let held = Self.footprintMB() - base, count = pool.pooledPanelCount
            spin(1.2)
            print(String(format: "BENCH cycle %d held=%.0fMB (%d panels) idle=%.0fMB (%d panels)", cycle, held, count, Self.footprintMB() - base, pool.pooledPanelCount))
        }
        // A prewarmed panel draws one pixel; one that showed a screenshot keeps
        // the whole surface.
        for round in 1...3 {
            _ = capture()
            spin(0.4)
            let held = Self.footprintMB() - base, count = pool.pooledPanelCount
            spin(1.2)
            print(String(format: "BENCH after capture %d held=%.0fMB (%d panels) idle=%.0fMB (%d panels)", round, held, count, Self.footprintMB() - base, pool.pooledPanelCount))
        }
        var warm: [Double] = [], tapped: [Double] = [], cold: [Double] = []
        _ = capture()
        for _ in 0..<15 { spin(0.1); warm.append(capture()) }
        for _ in 0..<15 {
            spin(0.9)
            autoreleasepool { pool.prewarm(screens: screens) }
            spin(0.083)
            tapped.append(capture())
        }
        for _ in 0..<15 { spin(0.9); cold.append(capture()) }
        spin(1.2)
        print("BENCH present ms: warm", stats(warm), "| released, first tap 83ms ahead", stats(tapped), "| released, no warning", stats(cold))
        print(String(format: "BENCH after 46 captures idle=%.0fMB", Self.footprintMB() - base))
    }

    func testOCR() throws {
        guard let mode = ProcessInfo.processInfo.environment["CLIP_IDLE_BENCH"], mode.hasPrefix("ocr") else { return }
        let base = Self.footprintMB()
        if mode == "ocr-pp" { PPOCREngine.shared.warmUp() } else { OCRService.warmUp() }
        Thread.sleep(forTimeInterval: 6)
        let warm = Self.footprintMB()
        let freed = malloc_zone_pressure_relief(nil, 0)
        Thread.sleep(forTimeInterval: 0.5)
        print(String(format: "BENCH %@ base=%.0f warm=+%.0f afterRelief=+%.0f (reported %.0fMB)", mode, base, warm - base, Self.footprintMB() - base, Double(freed) / 1_048_576))
    }
}
