// SPDX-License-Identifier: Apache-2.0
import AVFoundation

/// Seconds on a clock that never jumps and, unlike the audio system's own clock, keeps counting
/// while the phone sleeps. The film goes on during a phone call, so the film clock must too.
enum PhoneClock {
    private static let secondsPerTick: Double = {
        var base = mach_timebase_info_data_t()
        mach_timebase_info(&base)
        return Double(base.numer) / Double(base.denom) / 1_000_000_000
    }()

    static var now: Double { Double(mach_continuous_time()) * secondsPerTick }

    /// Converts a time stamp from the audio system.
    static func seconds(hostTime: UInt64) -> Double {
        let age = (Double(mach_absolute_time()) - Double(hostTime)) * secondsPerTick
        return now - age
    }
}
