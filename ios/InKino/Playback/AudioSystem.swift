// SPDX-License-Identifier: Apache-2.0
import AVFoundation

/// The phone's audio session, as far as a film session needs it.
@MainActor
protocol AudioSystem: AnyObject {
    var outputs: [AudioOutput] { get }
    /// Name of the microphone in use, for diagnostics.
    var inputDescription: String { get }
    /// Bluetooth and other delays the phone reports, for diagnostics.
    var outputLatency: Double { get }
    var onEvent: ((AudioSystemEvent) -> Void)? { get set }
    /// Called straight away, on any thread, when sound no longer plays on a personal device.
    var onPersonalOutputLost: (@Sendable () -> Void)? { get set }

    func activate() throws
    func deactivate()
}

enum AudioSystemEvent {
    case routeChanged
    /// A phone call, Siri, or another app has taken over; audio has already stopped.
    case interruptionBegan
    case interruptionEnded
    /// iOS restarted its audio services. Every player and recorder must be created again.
    case servicesReset
}

/// Plays through headphones while the iPhone's own microphone listens.
///
/// Only Bluetooth's music mode is allowed. With the hands-free mode, iOS would switch the
/// headphones to telephone quality and listen through their microphone, which suppresses the very
/// room sound the app needs. Without headphones, sound goes to the quiet earpiece rather than the
/// loudspeaker, because `defaultToSpeaker` is not set.
@MainActor
final class PhoneAudioSystem: AudioSystem {
    private let session = AVAudioSession.sharedInstance()
    private var observers: [NSObjectProtocol] = []
    var onEvent: ((AudioSystemEvent) -> Void)?
    var onPersonalOutputLost: (@Sendable () -> Void)? {
        didSet { lostHandler.set(onPersonalOutputLost) }
    }
    private let lostHandler = Handler()

    /// Lets the notification thread reach the current handler.
    private final class Handler: @unchecked Sendable {
        private let lock = NSLock()
        private var action: (@Sendable () -> Void)?

        func set(_ action: (@Sendable () -> Void)?) {
            lock.withLock { self.action = action }
        }

        func call() {
            lock.withLock { action }?()
        }
    }

    init() {
        // Chosen before the first film starts, so that the route shown to the user is the real one.
        try? configure()
        let center = NotificationCenter.default
        observers = [
            center.addObserver(
                forName: AVAudioSession.routeChangeNotification, object: session, queue: nil
            ) { [weak self, lostHandler] _ in
                // Mute first, on whatever thread this is, before anything can be heard.
                if Self.currentOutputs().personal == nil { lostHandler.call() }
                Task { @MainActor in self?.onEvent?(.routeChanged) }
            },
            center.addObserver(
                forName: AVAudioSession.interruptionNotification, object: session, queue: .main
            ) { [weak self] notification in
                let value =
                    notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
                let began = value == AVAudioSession.InterruptionType.began.rawValue
                MainActor.assumeIsolated {
                    self?.onEvent?(began ? .interruptionBegan : .interruptionEnded)
                }
            },
            center.addObserver(
                forName: AVAudioSession.mediaServicesWereResetNotification, object: session,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.onEvent?(.servicesReset) }
            },
        ]
    }

    deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    private nonisolated static func currentOutputs() -> [AudioOutput] {
        AVAudioSession.sharedInstance().currentRoute.outputs.map {
            AudioOutput(port: $0.portType, name: $0.portName)
        }
    }

    var outputs: [AudioOutput] { Self.currentOutputs() }

    var inputDescription: String {
        session.currentRoute.inputs.map { "\($0.portName) (\($0.portType.rawValue))" }
            .joined(separator: ", ")
    }

    var outputLatency: Double { session.outputLatency }

    private func configure() throws {
        try session.setCategory(.playAndRecord, mode: .default, options: .allowBluetoothA2DP)
    }

    func activate() throws {
        try configure()
        // Otherwise iOS drops the vibration on lock while the microphone is on.
        try? session.setAllowHapticsAndSystemSoundsDuringRecording(true)
        try session.setActive(true)
        chooseBuiltInMicrophone()
    }

    /// Wired headsets and USB devices bring their own microphone, which would hear the audio
    /// description instead of the film. The choice is only made when it's needed, because setting
    /// it can also change the output.
    private func chooseBuiltInMicrophone() {
        guard session.currentRoute.inputs.contains(where: { $0.portType != .builtInMic }),
            let builtIn = session.availableInputs?.first(where: { $0.portType == .builtInMic })
        else { return }
        try? session.setPreferredInput(builtIn)
    }

    func deactivate() {
        try? session.setActive(false, options: .notifyOthersOnDeactivation)
    }
}
