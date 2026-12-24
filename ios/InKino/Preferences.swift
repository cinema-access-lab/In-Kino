// SPDX-License-Identifier: Apache-2.0
import Foundation
import InKinoCore

/// The user's settings. They are saved as soon as they change.
@MainActor
final class Preferences: ObservableObject {
    private enum Key {
        static let server = "server_origin"
        static let subtitleSize = "subtitle_size"
        static let announceSubtitles = "announce_subtitles"
        static let vibrateOnLock = "vibrate_on_lock"
        static let descriptionShift = "ad_shift_ms"
        static let subtitleShift = "subtitle_shift_ms"
    }

    private let defaults: UserDefaults

    /// The catalogue server, or "" when none is set.
    @Published var server: String { didSet { defaults.set(server, forKey: Key.server) } }
    @Published var subtitleSize: Int {
        didSet { defaults.set(subtitleSize, forKey: Key.subtitleSize) }
    }
    @Published var announceSubtitles: Bool {
        didSet { defaults.set(announceSubtitles, forKey: Key.announceSubtitles) }
    }
    @Published var vibrateOnLock: Bool {
        didSet { defaults.set(vibrateOnLock, forKey: Key.vibrateOnLock) }
    }
    /// Lasting timing shifts in milliseconds; positive means earlier.
    @Published var descriptionShiftMs: Int {
        didSet { defaults.set(descriptionShiftMs, forKey: Key.descriptionShift) }
    }
    @Published var subtitleShiftMs: Int {
        didSet { defaults.set(subtitleShiftMs, forKey: Key.subtitleShift) }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        defaults.register(defaults: [
            Key.subtitleSize: SubtitleSize.standard, Key.vibrateOnLock: true,
        ])
        server = defaults.string(forKey: Key.server) ?? ""
        subtitleSize = defaults.integer(forKey: Key.subtitleSize)
        announceSubtitles = defaults.bool(forKey: Key.announceSubtitles)
        vibrateOnLock = defaults.bool(forKey: Key.vibrateOnLock)
        descriptionShiftMs = defaults.integer(forKey: Key.descriptionShift)
        subtitleShiftMs = defaults.integer(forKey: Key.subtitleShift)
    }
}
