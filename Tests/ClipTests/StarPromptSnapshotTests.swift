import AppKit
import XCTest
@testable import Clip

/// Renders the one-time star prompt offscreen. Writes star-prompt.png only
/// when `CLIP_SNAPSHOT_DIR` is set; otherwise just checks it lays out.
final class StarPromptSnapshotTests: XCTestCase {
    func testStarPromptLaysOut() throws {
        _ = NSApplication.shared
        let panel = StarPromptPanel()
        panel.appearance = NSAppearance(named: .aqua)
        let view = try XCTUnwrap(panel.contentView)
        view.layoutSubtreeIfNeeded()
        XCTAssertEqual(view.bounds.width, 360)
        XCTAssertGreaterThan(view.bounds.height, 80)

        guard let dir = ProcessInfo.processInfo.environment["CLIP_SNAPSHOT_DIR"] else { return }
        let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        let data = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        try data.write(to: URL(fileURLWithPath: dir).appendingPathComponent("star-prompt.png"))
    }
}
