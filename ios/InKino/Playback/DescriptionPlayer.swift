// SPDX-License-Identifier: Apache-2.0
import AVFoundation

/// Plays the audio description file.
protocol DescriptionPlayer: AnyObject, Sendable {
    var duration: Double { get }
    var position: Double { get }
    var isPlaying: Bool { get }
    var isMuted: Bool { get }

    /// Starts at a position, muted. Returns false if the phone refuses to play.
    func startMuted(at position: Double) -> Bool
    func unmute()
    func pause()
    /// Changes the speed slightly, keeping the pitch.
    func setRate(_ rate: Double)
}

/// All calls take a lock, because losing the headphones pauses the player from another thread.
final class FileDescriptionPlayer: DescriptionPlayer, @unchecked Sendable {
    /// Gives the hardware time to start, so that the first word lands at the right moment.
    private static let lead = 0.1

    private let lock = NSLock()
    private let player: AVAudioPlayer

    init(file: URL) throws {
        player = try AVAudioPlayer(contentsOf: file)
        player.enableRate = true
        player.volume = 0
        player.prepareToPlay()
    }

    var duration: Double { player.duration }
    var position: Double { lock.withLock { player.currentTime } }
    var isPlaying: Bool { lock.withLock { player.isPlaying } }
    var isMuted: Bool { lock.withLock { player.volume == 0 } }

    func startMuted(at position: Double) -> Bool {
        lock.withLock {
            player.pause()
            player.volume = 0
            player.rate = 1
            player.currentTime = min(position + Self.lead, player.duration)
            return player.play(atTime: player.deviceCurrentTime + Self.lead)
        }
    }

    func unmute() {
        lock.withLock { player.volume = 1 }
    }

    func pause() {
        lock.withLock {
            player.volume = 0
            player.pause()
        }
    }

    func setRate(_ rate: Double) {
        lock.withLock { player.rate = Float(rate) }
    }
}
