// SPDX-License-Identifier: Apache-2.0
import InKinoCore
import InKinoTestSupport
import XCTest

/// Walks through the app, checks each screen with Apple's accessibility audit, and watches a
/// generated film. The recording of the "cinema" goes through the real matcher.
final class ScreeningTests: XCTestCase {
    private static let film = SyntheticSoundtrack(seed: 712, durationSeconds: 90)
    private static let subtitles = """
        WEBVTT

        00:00.000 --> 01:30.000
        [Door creaks]
        Is anyone there?
        """

    private var folder: URL!

    override func setUpWithError() throws {
        continueAfterFailure = false
        folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: folder)
    }

    private func launch(language: String = "en", textSize: String? = nil) throws -> XCUIApplication
    {
        // An installed film, as FilmLibrary writes it, and the recording.
        try Self.film.csref().write(to: folder.appending(path: "fingerprint-1.csref"))
        try Self.wav(seconds: 90).write(to: folder.appending(path: "ad-2.wav"))
        try Data(Self.subtitles.utf8).write(to: folder.appending(path: "sdh-3.vtt"))
        let tracks = [
            ("fingerprint", "fingerprint-1.csref"), ("ad", "ad-2.wav"), ("sdh", "sdh-3.vtt"),
        ].map { ["kind": $0.0, "file": $0.1, "language": "en"] }
        let record: [String: Any] = [
            "versionID": "film", "title": "Sample Film", "label": "Cinema version",
            "tracks": tracks,
        ]
        try JSONSerialization.data(withJSONObject: record)
            .write(to: folder.appending(path: "installed.json"))
        try Self.film.microphone(from: 20, seconds: 60, rate: 44100)
            .withUnsafeBytes { Data($0) }
            .write(to: folder.appending(path: "microphone.s16"))

        let app = XCUIApplication()
        app.launchEnvironment["INKINO_TEST_FILM"] = folder.path
        app.launchEnvironment["INKINO_TEST_HEADPHONES"] = "Test Headphones"
        app.launchArguments = ["-AppleLanguages", "(\(language))", "-server_origin", ""]
        if let textSize {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", textSize]
        }
        app.launch()
        return app
    }

    /// A silent mono recording.
    private static func wav(seconds: Int) -> Data {
        let rate = 8000
        let bytes = seconds * rate * 2
        var data = Data("RIFF".utf8)
        func append<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        append(UInt32(36 + bytes))
        data.append(Data("WAVEfmt ".utf8))
        append(UInt32(16))
        append(UInt16(1))
        append(UInt16(1))
        append(UInt32(rate))
        append(UInt32(rate * 2))
        append(UInt16(2))
        append(UInt16(16))
        data.append(Data("data".utf8))
        append(UInt32(bytes))
        data.append(Data(count: bytes))
        return data
    }

    private func check(_ app: XCUIApplication, _ name: String) throws {
        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screenshot.name = name
        screenshot.lifetime = .keepAlways
        add(screenshot)
        // Report every problem on the screen, not only the first.
        continueAfterFailure = true
        defer { continueAfterFailure = false }
        try app.performAccessibilityAudit { issue in
            guard let element = issue.element else { return false }
            switch issue.auditType {
            // Buttons that can't be used yet are dimmed on purpose.
            case .contrast: return !element.isEnabled
            // One line that scrolls.
            case .textClipped: return element.elementType == .textField
            // Grows with the text size only as far as the subtitle still fits the screen.
            case .dynamicType: return name == "fullscreen"
            // Only things to tap need a large area.
            case .hitRegion: return element.elementType == .staticText
            default: return false
            }
        }
    }

    private func goBack(_ app: XCUIApplication) {
        app.navigationBars.buttons.firstMatch.tap()
    }

    func testScreens() throws {
        let app = try launch()
        try check(app, "home")

        app.buttons["Online Catalogue"].tap()
        XCTAssertTrue(app.buttons["Use the demo catalogue"].waitForExistence(timeout: 20))
        try check(app, "catalogue")
        goBack(app)

        app.buttons["Manual Player"].tap()
        XCTAssertTrue(app.buttons["Continue"].waitForExistence(timeout: 20))
        XCTAssertFalse(app.buttons["Continue"].isEnabled)
        try check(app, "manual")
        goBack(app)

        app.buttons["Menu"].tap()
        app.buttons["Settings"].tap()
        XCTAssertTrue(app.staticTexts["Catalogue server"].waitForExistence(timeout: 20))
        try check(app, "settings")
        goBack(app)

        app.buttons["Menu"].tap()
        app.buttons["About"].tap()
        XCTAssertTrue(app.staticTexts["License"].waitForExistence(timeout: 20))
        try check(app, "about")
    }

    func testFilmIsRecognizedAndSubtitlesAppear() throws {
        let app = try launch()
        app.buttons["My Films"].tap()
        let film = app.buttons["Sample Film, Cinema version. Downloaded. Open player."]
        XCTAssertTrue(film.waitForExistence(timeout: 20))
        try check(app, "library")
        film.tap()

        XCTAssertTrue(app.staticTexts["Synchronized"].waitForExistence(timeout: 40))
        XCTAssertTrue(
            app.staticTexts["Audio description plays through Test Headphones."].exists)
        let cue = app.buttons["[Door creaks]\nIs anyone there?"]
        XCTAssertTrue(cue.waitForExistence(timeout: 20))
        try check(app, "player")

        app.buttons["Fullscreen subtitles"].tap()
        let fullscreen = app.descendants(matching: .any)["fullscreen-subtitles"].firstMatch
        XCTAssertTrue(fullscreen.waitForExistence(timeout: 20))
        XCTAssertGreaterThan(app.frame.width, app.frame.height, "landscape")
        fullscreen.tap()
        XCTAssertTrue(app.buttons["Increase subtitle text size"].waitForExistence(timeout: 20))
        try check(app, "fullscreen")
        fullscreen.doubleTap()
        XCTAssertTrue(cue.waitForExistence(timeout: 20))
        XCTAssertGreaterThan(app.frame.height, app.frame.width, "portrait again")
    }

    func testGermanWithLargeText() throws {
        let app = try launch(
            language: "de", textSize: "UICTContentSizeCategoryAccessibilityXL")
        XCTAssertTrue(app.buttons["Meine Filme"].waitForExistence(timeout: 20))
        try check(app, "home-de-large")
        app.buttons["Meine Filme"].tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Sample Film'")).firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Synchron"].waitForExistence(timeout: 40))
        try check(app, "player-de-large")
    }
}
