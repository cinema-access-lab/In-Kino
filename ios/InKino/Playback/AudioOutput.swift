// SPDX-License-Identifier: Apache-2.0
import AVFoundation

/// Where the phone plays sound, and whether that counts as a personal listening device. Audio
/// description must never play out loud in a cinema.
///
/// Bluetooth music mode (A2DP) and USB audio are accepted although iOS can't tell headphones from
/// speakers there; the player shows the device's name instead. The phone's own speakers, Bluetooth
/// call audio, AirPlay, HDMI, and car audio are rejected.
struct AudioOutput: Equatable {
    let port: AVAudioSession.Port
    let name: String

    private static let personalPorts: Set<AVAudioSession.Port> = [
        .headphones, .bluetoothA2DP, .bluetoothLE, .usbAudio,
    ]

    var isPersonal: Bool { Self.personalPorts.contains(port) }

    /// "AirPods Pro" for Bluetooth and USB devices, "Wired headphones" for wired ones.
    var displayName: String {
        port == .headphones || name.isEmpty ? tr("device_wired_headphones") : name
    }
}

extension [AudioOutput] {
    /// The personal device that sound plays through. Nil if any of it goes somewhere else, for
    /// example when audio is shared between headphones and a speaker.
    var personal: AudioOutput? {
        allSatisfy(\.isPersonal) ? first : nil
    }
}
