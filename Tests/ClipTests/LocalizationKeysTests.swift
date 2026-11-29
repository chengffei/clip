import XCTest
@testable import Clip

/// Every key the app looks up must exist in all eight string tables, so pruning
/// unused keys can never drop one that is still shown, and no language falls
/// back to English for a string the others translate.
final class LocalizationKeysTests: XCTestCase {
    func testEveryLookedUpKeyExistsInEveryLanguage() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let defaults = try String(contentsOf: root.appendingPathComponent("Clip/Utilities/Defaults.swift"), encoding: .utf8)
        let regex = try NSRegularExpression(pattern: #"\bs\("([A-Za-z0-9_.]+)"\)"#)
        let keys = Set(regex.matches(in: defaults, range: NSRange(defaults.startIndex..., in: defaults)).compactMap {
            Range($0.range(at: 1), in: defaults).map { String(defaults[$0]) }
        })
        XCTAssertGreaterThan(keys.count, 100)
        for lang in AppLanguage.allCases.map(\.lprojName) {
            let url = root.appendingPathComponent("Resources/\(lang).lproj/Localizable.strings")
            let table = try XCTUnwrap(NSDictionary(contentsOf: url) as? [String: String])
            let missing = keys.subtracting(table.keys).sorted()
            XCTAssertEqual(missing, [], "\(lang) is missing \(missing)")
        }
    }
}
