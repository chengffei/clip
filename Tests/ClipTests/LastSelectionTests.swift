import AppKit
import XCTest
@testable import Clip

final class LastSelectionTests: XCTestCase {
    private let key = "lastSelectionScreenRect"

    func testLastSelectionRoundTripsAsIntegralRect() {
        let defaults = UserDefaults.standard
        let saved = defaults.object(forKey: key)
        defer { defaults.set(saved, forKey: key) }

        Defaults.lastSelectionScreenRect = NSRect(x: 10.4, y: -20.6, width: 300.2, height: 199.5)
        let rect = Defaults.lastSelectionScreenRect
        XCTAssertEqual(rect, NSRect(x: 10, y: -21, width: 301, height: 200))
    }

    func testTinyOrMalformedSelectionIsIgnored() {
        let defaults = UserDefaults.standard
        let saved = defaults.object(forKey: key)
        defer { defaults.set(saved, forKey: key) }

        Defaults.lastSelectionScreenRect = NSRect(x: 0, y: 0, width: 1, height: 100)
        XCTAssertNil(Defaults.lastSelectionScreenRect)

        defaults.set("1,2,three,4", forKey: key)
        XCTAssertNil(Defaults.lastSelectionScreenRect)

        Defaults.lastSelectionScreenRect = nil
        XCTAssertNil(defaults.object(forKey: key))
    }
}
