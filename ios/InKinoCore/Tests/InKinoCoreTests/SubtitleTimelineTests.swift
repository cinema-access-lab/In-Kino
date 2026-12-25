// SPDX-License-Identifier: Apache-2.0
import XCTest

@testable import InKinoCore

/// The same cases as SubtitleTimelineTest.java.
final class SubtitleTimelineTests: XCTestCase {
    private static let srt =
        "\u{FEFF}1\r\n00:00:01,000 --> 00:00:03,500\r\n[DOOR SLAMS]\r\n- We should go.\r\n\r\n"
        + "2\r\n00:00:03,000 --> 00:00:04,000\r\n<i>Hi!</i>\r\n\r\n"
        + "3\r\n00:01:04,050 --> 00:01:05,250\r\nMÜLLER: Grüß dich &amp; komm!\r\n"

    func testSrtCuesStartInclusiveAndEndExclusive() throws {
        let timeline = try SubtitleTimeline(text: Self.srt)
        XCTAssertEqual(timeline.cues.count, 3)
        XCTAssertEqual(timeline.text(atMs: -5), "")
        XCTAssertEqual(timeline.text(atMs: 999), "")
        XCTAssertEqual(timeline.text(atMs: 1000), "[DOOR SLAMS]\n- We should go.")
        XCTAssertEqual(timeline.text(atMs: 3500), "Hi!")
        XCTAssertEqual(timeline.text(atMs: 4000), "")
    }

    func testOverlappingCuesAreShownTogether() throws {
        let timeline = try SubtitleTimeline(text: Self.srt)
        XCTAssertEqual(timeline.text(atMs: 3000), "[DOOR SLAMS]\n- We should go.\nHi!")
    }

    func testUnicodeAndEntitiesSurviveAndTagsAreRemoved() throws {
        let timeline = try SubtitleTimeline(text: Self.srt)
        XCTAssertEqual(timeline.text(atMs: 64050), "MÜLLER: Grüß dich & komm!")
        let font = "1\n00:00:01,5 --> 00:00:02,000\n<FONT color=\"red\">Red</font> <3 <b>bold</b>"
        XCTAssertEqual(try SubtitleTimeline(text: font).text(atMs: 1500), "Red <3 bold")
    }

    func testWebVttWithCueSettingsIsParsed() throws {
        let timeline = try SubtitleTimeline(
            text: "WEBVTT\n\n00:05.000 --> 00:07.000 align:start position:5%\n[MUSIC]\n\n")
        XCTAssertEqual(timeline.text(atMs: 5000), "[MUSIC]")
        XCTAssertEqual(timeline.text(atMs: 7000), "")
    }

    func testWebVttNotesAndMalformedCuesAreSkipped() throws {
        let timeline = try SubtitleTimeline(
            text: "WEBVTT\n\nNOTE\nCaptions by someone --> licensed\n\n"
                + "1\n00:01.000 --> 00:02.000\nHello\n\n"
                + "2\n00:04.000 --> 00:03.000\nBackwards\n\n3\n00:70.000 --> 00:71.000\nNo\n")
        XCTAssertEqual(timeline.cues, [.init(startMs: 1000, endMs: 2000, text: "Hello")])
    }

    func testFileWithoutCuesIsRejected() {
        XCTAssertThrowsError(try SubtitleTimeline(text: "no cues"))
    }

    func testDemoSubtitlesAreParsed() throws {
        let file = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("demo/elephants-dream/subtitles.en.vtt")
        XCTAssertGreaterThan(try SubtitleTimeline(contentsOf: file).cues.count, 50)
    }

    func testSubtitleSizes() {
        XCTAssertEqual(SubtitleSize.next(after: 32, larger: true), 36)
        XCTAssertEqual(SubtitleSize.next(after: 48, larger: true), 56)
        XCTAssertEqual(SubtitleSize.next(after: 56, larger: false), 48)
        XCTAssertEqual(SubtitleSize.next(after: 48, larger: false), 44)
        XCTAssertEqual(SubtitleSize.next(after: 120, larger: true), 120)
        XCTAssertEqual(SubtitleSize.next(after: 22, larger: false), 22)
    }

    func testFilmTimes() {
        XCTAssertEqual(FilmTime.position(nil), "--:--:--.---")
        XCTAssertEqual(FilmTime.position(3725.25), "01:02:05.250")
        XCTAssertEqual(FilmTime.length(653), "10:53")
        XCTAssertEqual(FilmTime.length(5530), "1:32:10")
    }
}
