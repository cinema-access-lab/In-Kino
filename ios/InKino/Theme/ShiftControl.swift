// SPDX-License-Identifier: Apache-2.0
import SwiftUI

/// A timing shift in milliseconds. Positive means earlier, which matches how the player applies
/// it: the track plays what belongs to film time + shift.
enum Shift {
    static let step = 100
    static let limit = 5000

    static func moved(_ total: Int, by delta: Int) -> Int {
        max(-limit, min(limit, total + delta))
    }

    /// "No shift", "0.3 s earlier", or "0.2 s later", with the decimal separator of the locale.
    static func describe(_ ms: Int) -> String {
        if ms == 0 { return tr("shift_none") }
        let seconds = (Double(abs(ms)) / 1000).formatted(.number.precision(.fractionLength(1)))
        return tr(ms > 0 ? "shift_earlier" : "shift_later", seconds)
    }
}

/// Moves a track earlier or later in steps of 0.1 seconds. The value is a fixed base (for example
/// the one from Settings) plus the control's own part.
struct ShiftControl: View {
    let track: String
    var baseMs = 0
    @Binding var ownMs: Int

    private var total: Int { baseMs + ownMs }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(track).bodyText().accessibilityHidden(true)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    earlier
                    value.frame(maxWidth: .infinity)
                    later
                }
                // With very large text, the value goes above the buttons.
                VStack(spacing: 8) {
                    value
                    HStack(spacing: 8) {
                        earlier
                        later
                    }
                }
            }
        }
    }

    private var value: some View {
        Text(Shift.describe(total))
            .scaledFont(17, .medium)
            .foregroundStyle(Theme.text)
            .multilineTextAlignment(.center)
            .accessibilityLabel(tr("shift_value_description", track, Shift.describe(total)))
    }

    private var earlier: some View {
        Button(tr("shift_earlier_button")) { move(by: Shift.step) }
            .buttonStyle(.secondary)
            .accessibilityLabel(tr("shift_earlier_description", track))
    }

    private var later: some View {
        Button(tr("shift_later_button")) { move(by: -Shift.step) }
            .buttonStyle(.secondary)
            .accessibilityLabel(tr("shift_later_description", track))
    }

    private func move(by delta: Int) {
        let moved = Shift.moved(total, by: delta)
        guard moved != total else { return }
        ownMs = moved - baseMs
        Announcement.post(tr("shift_value_description", track, Shift.describe(moved)))
    }
}
