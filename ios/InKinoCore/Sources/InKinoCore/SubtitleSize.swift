// SPDX-License-Identifier: Apache-2.0

/// Sizes for fullscreen subtitles, in points before the system's text size setting is applied.
public enum SubtitleSize {
    public static let standard = 32
    public static let range = 22...120

    /// The next size up or down: steps of 4 points, and 8 points above 48.
    public static func next(after current: Int, larger: Bool) -> Int {
        let step = (larger ? current : current - 1) >= 48 ? 8 : 4
        let next = larger ? current + step : current - step
        return min(range.upperBound, max(range.lowerBound, next))
    }
}
