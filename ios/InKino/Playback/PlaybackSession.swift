// SPDX-License-Identifier: Apache-2.0
import AVFoundation
import InKinoCore
import UIKit

/// The files of the film being watched.
struct FilmFiles {
    /// Nil for files chosen in the Manual Player.
    var title: String?
    var fingerprint: URL
    var audioDescription: URL?
    var subtitles: URL?
}

/// One screening: the microphone, matching, the film clock, audio description, and the current
/// subtitle. The player screen only shows it. The rules follow PlaybackSession.java and
/// docs/sync-correction.md.
///
/// It keeps running with the screen off, because the microphone and the player count as background
/// audio. Experimental: not ready for audiences.
@MainActor
final class PlaybackSession: ObservableObject {
    /// How a status reads at a glance. The text always says it too.
    enum Tone {
        case neutral, active, ok, warning, error
    }

    /// The parts of the phone a session uses; tests replace them.
    struct Phone {
        var audio: AudioSystem
        var microphone: Microphone
        var makePlayer: @Sendable (URL) throws -> DescriptionPlayer
        var now: @MainActor () -> Double
        var isActive: @MainActor () -> Bool
        var vibrate: @MainActor () -> Void
        /// Finds the film position in recorded samples.
        var match: @Sendable ([Int16], LandmarkMatcher) -> LandmarkMatcher.Result
    }

    private static let windowSeconds = 8
    private static let tickSeconds = 0.25
    private static let ticksPerAnalysis = 8
    /// Audio description this far off, for this long, is a playback failure, not drift.
    private static let failureSeconds = 5.0
    private static let failureDuration = 3.0
    private static let testSeconds = 10.0

    // MARK: What the player shows

    @Published private(set) var status = tr("player_preparing")
    @Published private(set) var tone = Tone.neutral
    /// Where the film is, in seconds, or nil before it is recognized.
    @Published private(set) var position: Double?
    @Published private(set) var cue = ""
    /// The headphones in use, or nil when there are none.
    @Published private(set) var output: AudioOutput?
    @Published private(set) var isListening = false
    @Published private(set) var needsPermission = false
    @Published private(set) var isDescriptionEnabled = true
    /// Shifts for this screening only, added to the ones in Settings. Positive means earlier.
    @Published private(set) var descriptionShiftMs = 0
    @Published private(set) var subtitleShiftMs = 0
    @Published private(set) var diagnostics = Diagnostics()

    /// For developers; always in English.
    struct Diagnostics: Equatable {
        var match = "No match yet"
        var clock = ""
        var audio = ""
        var description = "No audio loaded"
        var isTestingDescription = false
    }

    var hasDescription: Bool { files.audioDescription != nil }
    var hasSubtitles: Bool { files.subtitles != nil }
    var title: String? { files.title }

    // MARK: State

    private let files: FilmFiles
    private let preferences: Preferences
    private let phone: Phone
    private let nowPlaying = NowPlaying()

    private var matcher: LandmarkMatcher?
    private var player: DescriptionPlayer?
    private var subtitles: SubtitleTimeline?
    private var loop: Task<Void, Never>?
    private var ended = false

    private var clock: SyncClock?
    private let ring = AudioRing(sampleRate: microphoneSampleRate, historySeconds: 12)
    /// Goes up with every start and stop, so that late results of an earlier run are dropped.
    private var run = 0
    private var ticks = 0
    private var isAnalyzing = false
    private var lastAnalyzedEnd = 0.0
    private var isInterrupted = false
    private var startsWhenActive = false

    private var lastState: SyncClock.State?
    private var observedLockGeneration = 0
    /// Whether the description has been started at the right position and only needs to follow.
    private var isPrimed = false
    private var appliedRate = 1.0
    private var divergedSince: Double?
    private var testEnd: Double?

    private var logStart = 0.0
    private(set) var log = "elapsed_s,state,film_s,best_votes,margin_ratio,ad_position_s,details\n"

    init(files: FilmFiles, preferences: Preferences, phone: Phone? = nil) {
        let phone = phone ?? .current
        self.files = files
        self.preferences = preferences
        self.phone = phone
        phone.audio.onEvent = { [weak self] in self?.handle($0) }
        phone.microphone.onStopped = { [weak self] in self?.restartMicrophone() }
        output = phone.audio.outputs.personal
    }

    // MARK: Lifecycle

    /// Loads the film and starts listening: opening the player means watching now.
    func begin() {
        Task {
            await load()
            await listen()
        }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(Self.tickSeconds))
                guard let self, !self.ended else { return }
                self.tick()
            }
        }
    }

    /// Ends the screening for good.
    func end() {
        guard !ended else { return }
        ended = true
        loop?.cancel()
        stopListening()
        endDescriptionTest("Session ended")
        player = nil
        phone.audio.onEvent = nil
        phone.audio.onPersonalOutputLost = nil
        phone.microphone.onStopped = nil
        phone.audio.deactivate()
        nowPlaying.clear()
    }

    private func show(_ text: String, _ tone: Tone) {
        if status != text { status = text }
        if self.tone != tone { self.tone = tone }
    }

    func load() async {
        show(tr("loading_fingerprint"), .neutral)
        // Large files are read off the main thread.
        let files = files
        let fingerprint = await Self.inBackground {
            try FingerprintReference(contentsOf: files.fingerprint)
        }
        switch fingerprint {
        case .success(let reference):
            matcher = LandmarkMatcher(reference: reference)
            show(tr("player_ready_film"), .neutral)
        case .failure(let error):
            show("\(tr("fingerprint_error")). \(error.localizedDescription)", .error)
        }
        if let file = files.subtitles {
            switch await Self.inBackground({ try SubtitleTimeline(contentsOf: file) }) {
            case .success(let timeline): subtitles = timeline
            case .failure(let error):
                show(tr("sdh_error", error.localizedDescription), .error)
            }
        }
        await loadPlayer()
    }

    private func loadPlayer() async {
        guard let file = files.audioDescription else { return }
        let makePlayer = phone.makePlayer
        switch await Self.inBackground({ try makePlayer(file) }) {
        case .success(let player):
            guard !ended else { return }
            self.player = player
            isPrimed = false
            phone.audio.onPersonalOutputLost = { player.pause() }
            describe("Ready")
        case .failure(let error):
            show(tr("ad_decode_failed"), .error)
            describe("Cannot open the file: \(error.localizedDescription)")
        }
    }

    private static func inBackground<T: Sendable>(
        _ work: @escaping @Sendable () throws -> T
    ) async -> Result<T, Error> {
        await Task.detached { Result { try work() } }.value
    }

    // MARK: Listening

    /// Starts listening, after asking for the microphone the first time.
    func listen() async {
        guard !ended, !isListening, matcher != nil else { return }
        let granted = await phone.microphone.requestPermission()
        guard !ended, !isListening else { return }
        needsPermission = !granted
        guard granted else {
            show(tr("mic_permission_required"), .error)
            return
        }
        // iOS doesn't let an app in the background switch the microphone on.
        guard phone.isActive() else {
            startsWhenActive = true
            return
        }
        startListening()
    }

    func appBecameActive() {
        if isInterrupted {
            resumeAfterInterruption()
        } else if startsWhenActive || needsPermission {
            startsWhenActive = false
            Task { await listen() }
        }
    }

    private func startListening() {
        guard let matcher else { return }
        endDescriptionTest("Test stopped: listening started")
        do {
            try startMicrophone()
        } catch {
            failMicrophone(error)
            return
        }
        clock = SyncClock(duration: matcher.reference.durationSeconds)
        run += 1
        ticks = 0
        isAnalyzing = false
        lastAnalyzedEnd = 0
        isPrimed = false
        observedLockGeneration = 0
        lastState = .searching
        logStart = phone.now()
        isListening = true
        diagnostics.match = "Waiting for the first eight seconds"
        show(tr("status_listening"), .active)
        nowPlaying.start(title: files.title ?? tr("home_manual_player")) { [weak self] enabled in
            self?.setDescriptionEnabled(enabled)
        }
    }

    private func startMicrophone() throws {
        try phone.audio.activate()
        ring.clear()
        try phone.microphone.start(into: ring)
    }

    private func failMicrophone(_ error: Error) {
        stopListening()
        show("\(tr("microphone_error")). \(error.localizedDescription)", .error)
    }

    func stopListening() {
        let wasListening = isListening
        isListening = false
        isInterrupted = false
        run += 1
        phone.microphone.stop()
        pauseDescription()
        clock = nil
        lastState = nil
        position = nil
        cue = ""
        if wasListening { show(tr("status_stopped"), .neutral) }
    }

    /// Records again after the audio hardware changed, for example with new headphones.
    private func restartMicrophone() {
        guard isListening, !isInterrupted else { return }
        do {
            try startMicrophone()
        } catch {
            // iOS sometimes reports the interruption that caused this only afterwards. The film
            // clock keeps running, and coming back to the app tries again.
            isInterrupted = true
        }
    }

    private func handle(_ event: AudioSystemEvent) {
        switch event {
        case .routeChanged:
            checkOutput()
        case .interruptionBegan:
            endDescriptionTest("Test stopped: interrupted")
            guard isListening else { return }
            isInterrupted = true
            phone.microphone.stop()
            pauseDescription()
        case .interruptionEnded:
            resumeAfterInterruption()
        case .servicesReset:
            player = nil
            pauseDescription()
            Task {
                await loadPlayer()
                restartMicrophone()
            }
        }
    }

    /// The film clock kept running, so everything continues at the current film position.
    private func resumeAfterInterruption() {
        guard isListening, isInterrupted else { return }
        do {
            try startMicrophone()
            isInterrupted = false
            isPrimed = false
        } catch {
            // Not allowed yet, for example in the background. Coming back to the app tries again.
        }
    }

    // MARK: Matching

    /// Looks for the last eight seconds in the film.
    func analyze() async {
        guard isListening, !isInterrupted, !isAnalyzing, let matcher,
            let snapshot = ring.recent(Self.windowSeconds * microphoneSampleRate),
            snapshot.endSeconds > lastAnalyzedEnd
        else { return }
        isAnalyzing = true
        lastAnalyzedEnd = snapshot.endSeconds
        let run = run
        let match = phone.match
        let result = await Task.detached(priority: .userInitiated) {
            match(snapshot.samples, matcher)
        }.value
        guard run == self.run else { return }
        isAnalyzing = false
        if result.matched {
            clock?.observe(
                film: result.queryStartSeconds + Double(Self.windowSeconds),
                at: snapshot.endSeconds)
        }
        diagnostics.match = String(
            format: "Candidate: %@ · votes %ld · margin %.2f · landmarks %ld",
            result.matched ? "yes" : "no", result.bestVotes, result.ratio, result.queryCount)
        appendToLog(result)
    }

    private func appendToLog(_ result: LandmarkMatcher.Result) {
        guard let clock, log.utf8.count < 1_000_000 else { return }
        let now = phone.now()
        log += String(
            format: "%.3f,%@,%.3f,%ld,%.3f,%.3f,%@\n", now - logStart, clock.state(now).rawValue,
            clock.estimate(now) ?? .nan, result.bestVotes, result.ratio, player?.position ?? -1,
            result.reason)
    }

    // MARK: Clock tick

    /// Brings everything in line with the film clock, four times a second.
    func tick() {
        let now = phone.now()
        if let clock, isListening {
            follow(clock, now)
            ticks += 1
            if ticks % Self.ticksPerAnalysis == 0 { Task { await analyze() } }
        }
        checkOutput()
        if let testEnd, now >= testEnd { endDescriptionTest("Test finished after 10 seconds") }
        updateDiagnostics(now)
    }

    private func follow(_ clock: SyncClock, _ now: Double) {
        let state = clock.state(now)
        let film = state.hasVerifiedOrigin ? clock.estimate(now) : nil
        // After a confirmed jump, the description moves to the new position with the subtitles.
        if observedLockGeneration > 0, clock.lockGeneration != observedLockGeneration {
            isPrimed = false
        }
        observedLockGeneration = clock.lockGeneration
        position = film
        if isInterrupted {
            show(tr("status_interrupted"), .warning)
        } else {
            switch state {
            case .locked: show(tr("status_synchronized"), .ok)
            case .holdover: show(tr("status_holdover"), .warning)
            case .seekCandidate: show(tr("status_checking_jump"), .warning)
            case .verifying: show(tr("status_verifying"), .active)
            case .searching: show(tr("status_listening"), .active)
            }
        }
        // Confirm a new lock, but not the return from a checked jump.
        if state == .locked, let lastState, lastState != .locked, lastState != .seekCandidate,
            preferences.vibrateOnLock
        {
            phone.vibrate()
        }
        lastState = state

        updateDescription(state, film: film, now)
        applyRate(clock.playbackRate(now))
        let cue = film.map { self.cue(atFilm: $0) } ?? ""
        if self.cue != cue { self.cue = cue }
        nowPlaying.update(
            film: film, duration: matcher?.reference.durationSeconds ?? 0,
            isDescriptionEnabled: isDescriptionEnabled)
    }

    private func cue(atFilm seconds: Double) -> String {
        let shift = Double(preferences.subtitleShiftMs + subtitleShiftMs) / 1000
        return subtitles?.text(atMs: Int(((seconds + shift) * 1000).rounded())) ?? ""
    }

    func setSubtitleShift(ms: Int) {
        subtitleShiftMs = ms
    }

    // MARK: Audio description

    /// Switches the description on or off. Synchronization and subtitles carry on.
    func setDescriptionEnabled(_ enabled: Bool) {
        guard hasDescription, enabled != isDescriptionEnabled else { return }
        isDescriptionEnabled = enabled
        // Switched on again, it starts at the current film position.
        if enabled { isPrimed = false } else { pauseDescription() }
    }

    func setDescriptionShift(ms: Int) {
        descriptionShiftMs = ms
        // Small shifts are below the limits for a correction, so move to the new position once.
        isPrimed = false
    }

    private var descriptionOffset: Double {
        Double(preferences.descriptionShiftMs + descriptionShiftMs) / 1000
    }

    private func describe(_ text: String) {
        if diagnostics.description != text { diagnostics.description = text }
    }

    private func pauseDescription() {
        player?.pause()
        isPrimed = false
        divergedSince = nil
    }

    private func updateDescription(_ state: SyncClock.State, film: Double?, _ now: Double) {
        guard let player, testEnd == nil, !isInterrupted else { return }
        guard isDescriptionEnabled else { return }
        guard output != nil else {
            pauseDescription()
            describe("Blocked: no headphones")
            return
        }
        guard let film else {
            pauseDescription()
            describe("Waiting for the first confirmed film position")
            return
        }
        // Something other than this class stopped the player: start it again.
        if isPrimed, !player.isPlaying { isPrimed = false }
        // Never chase an unconfirmed match. What is already playing carries on.
        if state == .seekCandidate || (state.defersCorrection && isPrimed) { return }

        let target = film + descriptionOffset
        guard target >= 0, target < player.duration else {
            pauseDescription()
            describe("Film position is outside the audio description")
            return
        }
        // Small errors are corrected by speed. Only a lasting large one, which means that playback
        // failed, moves the position.
        if isPrimed, abs(player.position - target) > Self.failureSeconds {
            divergedSince = divergedSince ?? now
        } else {
            divergedSince = nil
        }
        if let divergedSince, now - divergedSince >= Self.failureDuration { isPrimed = false }
        guard !isPrimed else { return }
        divergedSince = nil
        appliedRate = 1
        isPrimed = player.startMuted(at: target)
        describe(isPrimed ? "Started muted" : "The phone refused to play")
    }

    /// Keeps the description on the same gently corrected clock as the subtitles.
    private func applyRate(_ rate: Double) {
        guard let player, isPrimed, testEnd == nil, !player.isMuted,
            abs(rate - appliedRate) > 0.0001
        else { return }
        player.setRate(rate)
        appliedRate = rate
    }

    /// Mutes the description without headphones, and unmutes it once it really plays on them.
    private func checkOutput() {
        let personal = phone.audio.outputs.personal
        if output != personal { output = personal }
        guard let player, player.isPlaying else { return }
        if personal == nil {
            endDescriptionTest("Test stopped: no headphones")
            pauseDescription()
        } else if player.isMuted {
            player.unmute()
            describe("Playing")
        }
    }

    // MARK: Diagnostics

    /// Plays ten seconds of the description without synchronization, to test the headphones.
    func startDescriptionTest(at seconds: Double) {
        guard let player else { return describe("No audio loaded") }
        if isListening { stopListening() }
        do {
            // The same audio setup as during a film.
            try startMicrophone()
        } catch {
            return describe("Test failed: \(error.localizedDescription)")
        }
        checkOutput()
        guard output != nil else { return describe("Test blocked: connect headphones") }
        guard seconds >= 0, seconds < player.duration else {
            return describe("Position is outside the file (\(FilmTime.length(player.duration)))")
        }
        guard player.startMuted(at: seconds) else {
            return describe("Test failed: the phone refused to play")
        }
        testEnd = phone.now() + Self.testSeconds
        diagnostics.isTestingDescription = true
        describe("Test playing")
    }

    func endDescriptionTest(_ reason: String) {
        guard testEnd != nil else { return }
        testEnd = nil
        diagnostics.isTestingDescription = false
        phone.microphone.stop()
        pauseDescription()
        describe(reason)
    }

    /// Shows the subtitle at a position until the film clock takes over.
    func previewSubtitle(at seconds: Double) {
        let text = cue(atFilm: seconds)
        cue = text.isEmpty ? "No subtitle at that position" : text
    }

    private func updateDiagnostics(_ now: Double) {
        #if DEBUG
            if let clock {
                var lines = [
                    String(
                        format: "Clock %@ · %@ · remaining %+.3f s · rate %.4f",
                        clock.state(now).rawValue, clock.lastAction.rawValue,
                        clock.slewRemaining(now), clock.playbackRate(now))
                ]
                if let age = clock.confirmedAge(now) {
                    lines.append(String(format: "Last confirmed match %.0f s ago", age))
                }
                if let player, player.isPlaying, let film = clock.estimate(now) {
                    let error = player.position - film - descriptionOffset
                    lines.append(String(format: "Description − film %+.2f s", error))
                }
                diagnostics.clock = lines.joined(separator: "\n")
            }
            let audio = phone.audio
            let outputs = audio.outputs.map { "\($0.name) (\($0.port.rawValue))" }
            diagnostics.audio =
                "Microphone: \(audio.inputDescription)\n"
                + String(format: "Microphone level: %.3f\n", phone.microphone.level)
                + "Output: \(outputs.joined(separator: ", "))\n"
                + String(format: "Reported output delay: %.0f ms", audio.outputLatency * 1000)
        #endif
    }
}

extension PlaybackSession.Phone {
    @MainActor
    static var current: Self {
        var phone = Self(
            audio: PhoneAudioSystem(), microphone: PhoneMicrophone(),
            makePlayer: { try FileDescriptionPlayer(file: $0) }, now: { PhoneClock.now },
            isActive: { UIApplication.shared.applicationState != .background },
            vibrate: LockVibration.play,
            match: { samples, matcher in
                matcher.match(
                    LandmarkExtractor.extract(LandmarkExtractor.downsample44100(samples)))
            })
        #if DEBUG
            TestFilm.replaceAudioIfRequested(in: &phone)
        #endif
        return phone
    }
}

/// A short vibration, also with the screen off.
@MainActor
enum LockVibration {
    static func play() {
        if UIApplication.shared.applicationState == .active {
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        } else {
            AudioServicesPlaySystemSound(kSystemSoundID_Vibrate)
        }
    }
}
