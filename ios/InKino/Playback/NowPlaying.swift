// SPDX-License-Identifier: Apache-2.0
import MediaPlayer

/// Shows the film on the lock screen and in Control Center. Play and pause, there and on the
/// headphones, switch the audio description on and off; the film itself can't be paused.
@MainActor
final class NowPlaying {
    private var targets: [(MPRemoteCommand, Any)] = []
    private var title = ""
    private var shown: (isDescriptionEnabled: Bool, start: Double)?

    func start(title: String, onSwitch: @escaping @MainActor (Bool) -> Void) {
        clear()
        self.title = title
        let center = MPRemoteCommandCenter.shared()
        func add(_ command: MPRemoteCommand, _ action: @escaping @MainActor () -> Void) {
            let target = command.addTarget { _ in
                Task { @MainActor in action() }
                return .success
            }
            targets.append((command, target))
        }
        add(center.playCommand) { onSwitch(true) }
        add(center.pauseCommand) { onSwitch(false) }
        add(center.togglePlayPauseCommand) { [weak self] in
            onSwitch(!(self?.shown?.isDescriptionEnabled ?? true))
        }
    }

    /// Only passes changes on: iOS moves the position forward by itself.
    func update(film: Double?, duration: Double, isDescriptionEnabled: Bool) {
        guard let film else { return }
        let start = ProcessInfo.processInfo.systemUptime - film
        if let shown, shown.isDescriptionEnabled == isDescriptionEnabled,
            abs(shown.start - start) < 1
        {
            return
        }
        shown = (isDescriptionEnabled, start)
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: title,
            MPMediaItemPropertyArtist: "In-Kino",
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: film,
            MPNowPlayingInfoPropertyPlaybackRate: isDescriptionEnabled ? 1.0 : 0.0,
        ]
    }

    func clear() {
        for (command, target) in targets { command.removeTarget(target) }
        targets = []
        shown = nil
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }
}
