// SPDX-License-Identifier: Apache-2.0
import AVFoundation
import InKinoCore
import XCTest

@testable import InKino

/// A screening with a pretend phone: the tests decide the time, what the microphone recognizes,
/// and what is connected.
@MainActor
final class PlaybackSessionTests: XCTestCase {
    private var phone: FakePhone!
    private var session: PlaybackSession!
    private var preferences: Preferences!

    override func setUp() async throws {
        phone = FakePhone()
        let defaults = UserDefaults(suiteName: "tests")!
        defaults.removePersistentDomain(forName: "tests")
        preferences = Preferences(defaults: defaults)
        try await open()
    }

    override func tearDown() async throws {
        session.end()
    }

    private func open(subtitles: Bool = true) async throws {
        let shared = URL(filePath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "shared/testdata")
        let subtitleFile = FileManager.default.temporaryDirectory.appending(path: "test.srt")
        try "1\n00:00:20,000 --> 00:00:22,000\n[Door creaks]\n"
            .write(to: subtitleFile, atomically: true, encoding: .utf8)
        session = PlaybackSession(
            files: FilmFiles(
                title: "Film", fingerprint: shared.appending(path: "film.csref"),
                audioDescription: URL(filePath: "/ad.m4a"),
                subtitles: subtitles ? subtitleFile : nil),
            preferences: preferences, phone: phone.phone)
        await session.load()
    }

    /// The microphone hears the film at this position.
    private func hear(film: Double) async {
        phone.ring?.put([Int16](repeating: 1, count: 8 * 44100), endSeconds: phone.time)
        phone.heard.value.matched = true
        phone.heard.value.queryStartSeconds = film - 8
        await session.analyze()
        session.tick()
    }

    private func lock(at film: Double) async {
        await session.listen()
        await hear(film: film - 2)
        phone.advance(2)
        await hear(film: film)
        session.tick()
    }

    func testDescriptionStartsAfterTwoMatches() async {
        await session.listen()
        XCTAssertTrue(session.isListening)
        await hear(film: 10)
        XCTAssertEqual(session.status, tr("status_verifying"))
        XCTAssertFalse(phone.player.isPlaying)
        phone.advance(2)
        await hear(film: 12)
        XCTAssertEqual(session.status, tr("status_synchronized"))
        XCTAssertEqual(try XCTUnwrap(session.position), 12, accuracy: 0.001)
        XCTAssertTrue(phone.player.isPlaying)
        XCTAssertEqual(phone.player.position, 12, accuracy: 0.01)
        XCTAssertFalse(phone.player.isMuted)
        XCTAssertEqual(phone.vibrations, 1)
    }

    func testDescriptionNeverPlaysWithoutHeadphones() async {
        phone.audio.outputs = [.init(port: .builtInReceiver, name: "Receiver")]
        phone.audio.onEvent?(.routeChanged)
        await lock(at: 12)
        XCTAssertNil(session.output)
        XCTAssertFalse(phone.player.isPlaying)

        phone.advance(3)
        phone.audio.outputs = [.init(port: .bluetoothA2DP, name: "AirPods")]
        session.tick()
        session.tick()
        XCTAssertEqual(session.output?.displayName, "AirPods")
        XCTAssertEqual(phone.player.position, 15, accuracy: 0.01)
        XCTAssertFalse(phone.player.isMuted)

        phone.audio.outputs = [.init(port: .builtInSpeaker, name: "Speaker")]
        phone.audio.onPersonalOutputLost?()
        XCTAssertTrue(phone.player.isMuted, "muted before the next tick")
        session.tick()
        XCTAssertFalse(phone.player.isPlaying)
        XCTAssertTrue(session.isListening, "synchronization carries on")
    }

    func testOnlyPersonalOutputsCount() {
        func isPersonal(_ ports: AVAudioSession.Port...) -> Bool {
            ports.map { AudioOutput(port: $0, name: "x") }.personal != nil
        }
        XCTAssertTrue(isPersonal(.headphones))
        XCTAssertTrue(isPersonal(.bluetoothA2DP))
        XCTAssertTrue(isPersonal(.bluetoothLE))
        XCTAssertTrue(isPersonal(.usbAudio))
        XCTAssertTrue(isPersonal(.bluetoothA2DP, .bluetoothA2DP))
        XCTAssertFalse(isPersonal())
        XCTAssertFalse(isPersonal(.builtInSpeaker))
        XCTAssertFalse(isPersonal(.builtInReceiver))
        XCTAssertFalse(isPersonal(.bluetoothHFP))
        XCTAssertFalse(isPersonal(.airPlay))
        XCTAssertFalse(isPersonal(.carAudio))
        XCTAssertFalse(isPersonal(.HDMI))
        XCTAssertFalse(isPersonal(.bluetoothA2DP, .builtInSpeaker))
    }

    func testPlaybackContinuesWhenTheSignalIsLost() async {
        await lock(at: 12)
        phone.advance(20)
        session.tick()
        XCTAssertEqual(session.status, tr("status_holdover"))
        XCTAssertEqual(try XCTUnwrap(session.position), 32, accuracy: 0.001)
        XCTAssertTrue(phone.player.isPlaying)
        XCTAssertEqual(phone.player.starts, 1)
    }

    func testConfirmedJumpMovesDescriptionAndSubtitles() async {
        await lock(at: 12)
        phone.advance(2)
        await hear(film: 19)
        XCTAssertEqual(session.status, tr("status_checking_jump"))
        XCTAssertEqual(phone.player.starts, 1)
        XCTAssertEqual(session.cue, "")
        phone.advance(2)
        await hear(film: 21)
        XCTAssertEqual(phone.player.starts, 2)
        XCTAssertEqual(phone.player.position, 21, accuracy: 0.01)
        XCTAssertEqual(session.cue, "[Door creaks]")
        XCTAssertEqual(phone.vibrations, 1, "no vibration after a jump")
    }

    func testSmallErrorChangesTheSpeedOnly() async {
        await lock(at: 12)
        phone.advance(2)
        await hear(film: 14.3)
        phone.advance(2)
        await hear(film: 16.3)
        XCTAssertEqual(phone.player.rate, 1.005, accuracy: 1e-6)
        XCTAssertEqual(phone.player.starts, 1)
        phone.advance(61)
        session.tick()
        XCTAssertEqual(phone.player.rate, 1)
    }

    func testSwitchingTheDescriptionOffAndOn() async {
        await lock(at: 12)
        session.setDescriptionEnabled(false)
        XCTAssertFalse(phone.player.isPlaying)
        phone.advance(5)
        session.tick()
        XCTAssertFalse(phone.player.isPlaying)
        XCTAssertEqual(try XCTUnwrap(session.position), 17, accuracy: 0.001)
        session.setDescriptionEnabled(true)
        session.tick()
        XCTAssertEqual(phone.player.position, 17, accuracy: 0.01)
    }

    func testShiftsMoveTheTracksEarlier() async {
        preferences.descriptionShiftMs = 200
        preferences.subtitleShiftMs = 1000
        await lock(at: 18)
        XCTAssertEqual(phone.player.position, 18.2, accuracy: 0.01)
        XCTAssertEqual(session.cue, "")
        session.setDescriptionShift(ms: 300)
        session.setSubtitleShift(ms: 1000)
        session.tick()
        XCTAssertEqual(phone.player.position, 18.5, accuracy: 0.01)
        XCTAssertEqual(session.cue, "[Door creaks]")
    }

    func testPhoneCallPausesAndTheFilmGoesOn() async {
        await lock(at: 12)
        phone.audio.onEvent?(.interruptionBegan)
        XCTAssertFalse(phone.player.isPlaying)
        XCTAssertFalse(phone.microphone.isRunning)
        phone.advance(20)
        session.tick()
        XCTAssertEqual(session.status, tr("status_interrupted"))

        // Resuming fails at first; coming back to the app tries again.
        phone.microphone.fails = true
        phone.audio.onEvent?(.interruptionEnded)
        XCTAssertEqual(session.status, tr("status_interrupted"))
        XCTAssertTrue(session.isListening)
        phone.microphone.fails = false
        session.appBecameActive()
        session.tick()
        XCTAssertTrue(phone.microphone.isRunning)
        XCTAssertTrue(phone.player.isPlaying)
        XCTAssertEqual(phone.player.position, 32, accuracy: 0.01)
    }

    func testNewHeadphonesRestartTheMicrophone() async {
        await lock(at: 12)
        let starts = phone.microphone.starts
        phone.microphone.onStopped?()
        XCTAssertEqual(phone.microphone.starts, starts + 1)
        XCTAssertEqual(session.status, tr("status_synchronized"))
    }

    func testFailedPlaybackIsRestartedAfterThreeSeconds() async {
        await lock(at: 12)
        phone.player.offset += 8
        await hear(film: 12)
        XCTAssertEqual(phone.player.starts, 1)
        phone.advance(3.2)
        await hear(film: 15.2)
        XCTAssertEqual(phone.player.starts, 2)
        XCTAssertEqual(phone.player.position, 15.2, accuracy: 0.01)
    }

    func testRefusedPermissionIsExplainedAndTriedAgain() async {
        phone.microphone.isAllowed = false
        await session.listen()
        XCTAssertTrue(session.needsPermission)
        XCTAssertFalse(session.isListening)
        phone.microphone.isAllowed = true
        await session.listen()
        XCTAssertFalse(session.needsPermission)
        XCTAssertTrue(session.isListening)
    }

    func testListeningWaitsUntilTheAppIsVisible() async throws {
        phone.isActive = false
        await session.listen()
        XCTAssertFalse(session.isListening)
        phone.isActive = true
        session.appBecameActive()
        for _ in 0..<100 where !session.isListening {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(session.isListening)
    }

    func testEndingStopsEverything() async {
        await lock(at: 12)
        session.end()
        XCTAssertFalse(phone.player.isPlaying)
        XCTAssertFalse(phone.microphone.isRunning)
        XCTAssertFalse(phone.audio.isActive)
        XCTAssertFalse(session.isListening)
    }
}

// MARK: The pretend phone

@MainActor
private final class FakePhone {
    var time = 1000.0 { didSet { player.time = time } }
    var isActive = true
    var vibrations = 0
    let heard = Box(LandmarkMatcher.Result())
    let audio = FakeAudio()
    let microphone = FakeMicrophone()
    let player = FakePlayer()

    var ring: AudioRing? { microphone.ring }

    init() {
        player.time = time
    }

    func advance(_ seconds: Double) {
        time += seconds
    }

    var phone: PlaybackSession.Phone {
        let player = player
        let heard = heard
        return .init(
            audio: audio, microphone: microphone, makePlayer: { _ in player },
            now: { self.time }, isActive: { self.isActive }, vibrate: { self.vibrations += 1 },
            match: { _, _ in heard.value })
    }
}

private final class Box<Value>: @unchecked Sendable {
    var value: Value

    init(_ value: Value) {
        self.value = value
    }
}

@MainActor
private final class FakeAudio: AudioSystem {
    var outputs = [AudioOutput(port: .headphones, name: "Headphones")]
    let inputDescription = ""
    let outputLatency = 0.0
    var onEvent: ((AudioSystemEvent) -> Void)?
    var onPersonalOutputLost: (@Sendable () -> Void)?
    var isActive = false

    func activate() { isActive = true }
    func deactivate() { isActive = false }
}

@MainActor
private final class FakeMicrophone: Microphone {
    var onStopped: (() -> Void)?
    let level: Float = 0
    var isAllowed = true
    var fails = false
    var starts = 0
    var ring: AudioRing?
    var isRunning: Bool { ring != nil }

    func requestPermission() async -> Bool { isAllowed }

    func start(into ring: AudioRing) throws {
        if fails { throw MicrophoneError.unavailable }
        starts += 1
        self.ring = ring
    }

    func stop() { ring = nil }
}

/// Plays along with the pretend time.
private final class FakePlayer: DescriptionPlayer, @unchecked Sendable {
    let duration = 60.0
    var time = 0.0
    var offset = 0.0
    var starts = 0
    var rate = 1.0
    private(set) var isPlaying = false
    private(set) var isMuted = true
    var position: Double { time + offset }

    func startMuted(at position: Double) -> Bool {
        starts += 1
        offset = position - time
        isPlaying = true
        isMuted = true
        rate = 1
        return true
    }

    func unmute() { isMuted = false }

    func pause() {
        isPlaying = false
        isMuted = true
    }

    func setRate(_ rate: Double) { self.rate = rate }
}
