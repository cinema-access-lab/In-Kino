// SPDX-License-Identifier: Apache-2.0

/// The single film clock that audio description and subtitles follow. The rules are described in
/// docs/sync-correction.md; keep this in step with SyncClock.java.
///
/// Phone times are seconds on any monotonic clock.
public struct SyncClock {
    public enum State: String, Sendable {
        case searching = "SEARCHING"
        case verifying = "VERIFYING"
        case locked = "LOCKED"
        case seekCandidate = "SEEK_CANDIDATE"
        case holdover = "HOLDOVER"

        /// Whether the film position has been confirmed at least once. Audio description and
        /// subtitles then carry on, even if the microphone loses the film.
        public var hasVerifiedOrigin: Bool {
            self == .locked || self == .holdover || self == .seekCandidate
        }

        /// Whether audio description that is already playing should be left alone.
        public var defersCorrection: Bool {
            self == .holdover || self == .seekCandidate
        }
    }

    public enum Correction: String, Sendable {
        case none = "NONE"
        case withinTolerance = "WITHIN_TOLERANCE"
        case slew = "SLEW"
        case seek = "SEEK"
    }

    /// Errors up to this are measurement noise and cause no correction.
    public static let toleranceSeconds = 0.100
    /// Above this, two matches that agree mean the film has jumped.
    public static let seekThresholdSeconds = 1.500
    /// The largest change of speed for a gradual correction (0.5%).
    public static let maxSlewFraction = 0.005

    private static let confirmMatchSeconds = 0.35
    private static let candidateExpirySeconds = 12.0
    private static let holdoverAfterSeconds = 5.0

    private struct Candidate {
        var film: Double
        var phone: Double
        var count: Int
    }

    private let duration: Double
    private var filmAnchor = 0.0
    private var phoneAnchor = 0.0
    private var confirmedAt = 0.0
    private var candidate: Candidate?
    /// Signed seconds still to be caught up, spread out over time.
    private var desiredSlew = 0.0

    public private(set) var hasLock = false
    /// Goes up with every first lock and every confirmed jump.
    public private(set) var lockGeneration = 0
    public private(set) var lastAction = Correction.none

    public init(duration: Double) {
        self.duration = duration
    }

    private static func clip(_ value: Double, _ limit: Double) -> Double {
        max(-limit, min(limit, value))
    }

    private func accruedSlew(_ now: Double) -> Double {
        guard hasLock else { return 0 }
        return Self.clip(desiredSlew, Self.maxSlewFraction * max(0, now - phoneAnchor))
    }

    /// The film position, or nil before the first lock.
    public func estimate(_ now: Double) -> Double? {
        guard hasLock else { return nil }
        let position = filmAnchor + max(0, now - phoneAnchor) + accruedSlew(now)
        return max(0, min(duration, position))
    }

    /// The speed at which audio description must play to follow this clock.
    public func playbackRate(_ now: Double) -> Double {
        guard hasLock, now >= phoneAnchor,
            abs(desiredSlew) - Self.maxSlewFraction * (now - phoneAnchor) > 0.000001
        else { return 1 }
        return desiredSlew > 0 ? 1 + Self.maxSlewFraction : 1 - Self.maxSlewFraction
    }

    public func slewRemaining(_ now: Double) -> Double {
        hasLock ? desiredSlew - accruedSlew(now) : 0
    }

    /// Moves the anchor to `now`, keeping the part of a slew that has already played.
    private mutating func roll(to now: Double) {
        guard let position = estimate(now) else { return }
        let used = accruedSlew(now)
        filmAnchor = position
        phoneAnchor = now
        desiredSlew -= used
        if abs(desiredSlew) < 0.000001 { desiredSlew = 0 }
    }

    /// Takes a match: the film was at `film` when the phone's clock showed `phone`.
    public mutating func observe(film: Double, at phone: Double) {
        guard film.isFinite, phone.isFinite, film >= 0, film <= duration + 1 else { return }
        let error = estimate(phone).map { film - $0 }
        if let error, abs(error) <= Self.toleranceSeconds {
            roll(to: phone)
            // What is left can't be told apart from measurement noise, so end an active slew
            // rather than hunting around zero.
            desiredSlew = 0
            confirmedAt = phone
            candidate = nil
            lastAction = .withinTolerance
            return
        }

        // A second match, taken later, must agree with the first at normal film speed.
        var count = 1
        if let candidate, phone - candidate.phone <= Self.candidateExpirySeconds,
            phone > candidate.phone + 0.3,
            abs(film - (candidate.film + phone - candidate.phone)) <= Self.confirmMatchSeconds
        {
            count = candidate.count + 1
        }
        guard count >= 2 else {
            candidate = Candidate(film: film, phone: phone, count: count)
            return
        }
        candidate = nil
        confirmedAt = phone
        if let error, abs(error) <= Self.seekThresholdSeconds {
            // Catch up gradually, without changing the position at this instant.
            roll(to: phone)
            desiredSlew = Self.clip(error, Self.seekThresholdSeconds)
            lastAction = .slew
        } else {
            filmAnchor = film
            phoneAnchor = phone
            desiredSlew = 0
            hasLock = true
            lockGeneration += 1
            lastAction = .seek
        }
    }

    public func state(_ now: Double) -> State {
        guard hasLock else { return candidate == nil ? .searching : .verifying }
        if now - confirmedAt >= Self.holdoverAfterSeconds { return .holdover }
        return candidate == nil ? .locked : .seekCandidate
    }

    /// Seconds since a match last confirmed the position, or nil before the first lock.
    public func confirmedAge(_ now: Double) -> Double? {
        hasLock ? max(0, now - confirmedAt) : nil
    }
}
