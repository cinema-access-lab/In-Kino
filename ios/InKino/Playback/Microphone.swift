// SPDX-License-Identifier: Apache-2.0
import AVFoundation
import InKinoCore

/// Fills a ring with what the microphone hears, as 16-bit mono at `sampleRate`.
@MainActor
protocol Microphone: AnyObject {
    /// Called when the audio hardware changed and recording has to be started again.
    var onStopped: (() -> Void)? { get set }
    /// The loudest recent sample, from 0 to 1, for diagnostics.
    var level: Float { get }

    /// Asks the user for permission if that hasn't happened yet.
    func requestPermission() async -> Bool
    func start(into ring: AudioRing) throws
    func stop()
}

/// The rate the fingerprint code expects from the microphone.
let microphoneSampleRate = 44100

enum MicrophoneError: LocalizedError {
    case unavailable

    var errorDescription: String? { tr("mic_init_failed") }
}

@MainActor
final class PhoneMicrophone: Microphone {
    private var engine: AVAudioEngine?
    private var observer: NSObjectProtocol?
    private var recorder: Recorder?
    var onStopped: (() -> Void)?

    var level: Float { recorder?.level ?? 0 }

    func requestPermission() async -> Bool {
        await AVAudioApplication.requestRecordPermission()
    }

    func start(into ring: AudioRing) throws {
        stop()
        // A new engine each time: the hardware's format can change with the headphones.
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0,
            let recorder = Recorder(from: format, into: ring)
        else { throw MicrophoneError.unavailable }
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { buffer, time in
            recorder.record(buffer, at: time)
        }
        observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.onStopped?() }
        }
        self.engine = engine
        self.recorder = recorder
        engine.prepare()
        do {
            try engine.start()
        } catch {
            stop()
            throw error
        }
    }

    func stop() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        recorder = nil
    }
}

/// Converts the hardware's format on the audio system's thread.
private final class Recorder: @unchecked Sendable {
    private let ring: AudioRing
    private let converter: AVAudioConverter
    private let output: AVAudioFormat
    private let lock = NSLock()
    private var loudest: Float = 0

    init?(from input: AVAudioFormat, into ring: AudioRing) {
        guard
            let output = AVAudioFormat(
                commonFormat: .pcmFormatInt16, sampleRate: Double(microphoneSampleRate),
                channels: 1, interleaved: true),
            let converter = AVAudioConverter(from: input, to: output)
        else { return nil }
        converter.downmix = true
        converter.primeMethod = .none
        self.ring = ring
        self.output = output
        self.converter = converter
    }

    var level: Float { lock.withLock { loudest } }

    func record(_ buffer: AVAudioPCMBuffer, at time: AVAudioTime) {
        let seconds = Double(buffer.frameLength) / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(seconds * output.sampleRate) + 64
        guard let converted = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: capacity) else {
            return
        }
        var pending: AVAudioPCMBuffer? = buffer
        converter.convert(to: converted, error: nil) { _, status in
            // More input follows with the next buffer, so this is a pause, not the end.
            status.pointee = pending == nil ? .noDataNow : .haveData
            defer { pending = nil }
            return pending
        }
        guard let samples = converted.int16ChannelData?[0], converted.frameLength > 0 else {
            return
        }
        // The time stamp belongs to the first sample.
        let start =
            time.isHostTimeValid
            ? PhoneClock.seconds(hostTime: time.hostTime) : PhoneClock.now - seconds
        let recorded = UnsafeBufferPointer(start: samples, count: Int(converted.frameLength))
        ring.put(recorded, endSeconds: start + seconds)
        let peak = recorded.reduce(0) { max($0, abs(Float($1))) } / 32768
        lock.withLock { loudest = max(peak, loudest * 0.8) }
    }
}
