// SPDX-License-Identifier: Apache-2.0
#if DEBUG
    import AVFoundation
    import InKinoCore

    /// Lets the user interface tests run a whole screening in the simulator, which has neither a
    /// microphone nor headphones. Debug builds only.
    ///
    /// `INKINO_TEST_FILM` names a folder with an installed film, plus `microphone.s16`: what the
    /// microphone will hear, as 16-bit mono at 44,100 Hz. `INKINO_TEST_HEADPHONES` names the
    /// headphones to pretend are connected.
    @MainActor
    enum TestFilm {
        private static let environment = ProcessInfo.processInfo.environment

        private static var folder: URL? {
            environment["INKINO_TEST_FILM"].map { URL(filePath: $0) }
        }

        static func installIfRequested(in library: URL) {
            guard let folder else { return }
            let target = library.appending(path: "test/film")
            try? FileManager.default.removeItem(at: target)
            do {
                try FileManager.default.createDirectory(
                    at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try FileManager.default.copyItem(at: folder, to: target)
            } catch {
                fatalError("Cannot install the test film: \(error)")
            }
        }

        static func replaceAudioIfRequested(in phone: inout PlaybackSession.Phone) {
            guard let folder else { return }
            phone.microphone = RecordedMicrophone(file: folder.appending(path: "microphone.s16"))
            phone.audio = PretendAudioSystem(headphones: environment["INKINO_TEST_HEADPHONES"])
        }
    }

    /// Plays a recording into the ring in real time.
    @MainActor
    private final class RecordedMicrophone: Microphone {
        var onStopped: (() -> Void)?
        let level: Float = 0.5
        private let samples: [Int16]
        private var task: Task<Void, Never>?

        init(file: URL) {
            let data = (try? Data(contentsOf: file)) ?? Data()
            samples = data.withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
        }

        func requestPermission() async -> Bool { true }

        func start(into ring: AudioRing) throws {
            stop()
            let samples = samples
            let start = PhoneClock.now
            task = Task.detached {
                var sent = 0
                while !Task.isCancelled, sent < samples.count {
                    let elapsed = PhoneClock.now - start
                    let due = min(samples.count, Int(elapsed * Double(microphoneSampleRate)))
                    if due > sent {
                        ring.put(
                            Array(samples[sent..<due]),
                            endSeconds: start + Double(due) / Double(microphoneSampleRate))
                        sent = due
                    }
                    try? await Task.sleep(for: .milliseconds(50))
                }
            }
        }

        func stop() {
            task?.cancel()
            task = nil
        }
    }

    @MainActor
    private final class PretendAudioSystem: AudioSystem {
        let outputs: [AudioOutput]
        let inputDescription = "Recording"
        let outputLatency = 0.0
        var onEvent: ((AudioSystemEvent) -> Void)?
        var onPersonalOutputLost: (@Sendable () -> Void)?

        init(headphones: String?) {
            outputs = [
                headphones.map { AudioOutput(port: .bluetoothA2DP, name: $0) }
                    ?? AudioOutput(port: .builtInReceiver, name: "Receiver")
            ]
        }

        func activate() throws {}
        func deactivate() {}
    }
#endif
