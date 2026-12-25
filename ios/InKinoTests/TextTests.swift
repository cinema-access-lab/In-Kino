// SPDX-License-Identifier: Apache-2.0
import XCTest

@testable import InKino

final class TextTests: XCTestCase {
    func testEveryTextIsTranslated() throws {
        let languages = ["en", "de"]
        let tables = try languages.map { language -> [String: String] in
            let file = try XCTUnwrap(
                Bundle.main.url(
                    forResource: "Localizable", withExtension: "strings", subdirectory: nil,
                    localization: language))
            return try XCTUnwrap(NSDictionary(contentsOf: file) as? [String: String])
        }
        XCTAssertGreaterThan(tables[0].count, 100)
        XCTAssertEqual(Set(tables[0].keys), Set(tables[1].keys))
    }

    func testShiftStaysWithinItsLimits() {
        XCTAssertEqual(Shift.moved(300, by: Shift.step), 400)
        XCTAssertEqual(Shift.moved(Shift.limit, by: Shift.step), Shift.limit)
        XCTAssertEqual(Shift.moved(-Shift.limit, by: -Shift.step), -Shift.limit)
    }

    func testLongSubtitlesShrinkToFit() {
        let screen = CGSize(width: 700, height: 300)
        XCTAssertEqual(SubtitleFit.size(for: "Hi!", wanted: 32, in: screen), 32)
        XCTAssertEqual(SubtitleFit.size(for: "", wanted: 120, in: screen), 120)
        let word = SubtitleFit.size(for: "Donaudampfschifffahrt", wanted: 120, in: screen)
        XCTAssertLessThan(word, 100, "a long word must not be broken")
        let long = String(repeating: "Is anyone there? ", count: 80)
        XCTAssertEqual(
            SubtitleFit.size(for: long, wanted: 120, in: screen), SubtitleFit.smallest)
    }
}
