// SPDX-License-Identifier: Apache-2.0
import Foundation

/// Film positions and lengths as text.
public enum FilmTime {
    /// "00:12:05.250", or dashes before the film is recognized.
    public static func position(_ seconds: Double?) -> String {
        guard let seconds, seconds.isFinite, seconds >= 0 else { return "--:--:--.---" }
        let ms = Int((seconds * 1000).rounded())
        return String(
            format: "%02d:%02d:%02d.%03d", ms / 3_600_000, ms / 60_000 % 60, ms / 1000 % 60,
            ms % 1000)
    }

    /// "1:32:10" or "10:53".
    public static func length(_ seconds: Double) -> String {
        let s = Int(seconds.rounded())
        return s >= 3600
            ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
            : String(format: "%d:%02d", s / 60, s % 60)
    }
}
