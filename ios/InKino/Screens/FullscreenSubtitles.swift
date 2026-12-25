// SPDX-License-Identifier: Apache-2.0
import InKinoCore
import SwiftUI

/// Subtitles on a black screen in landscape. A double tap leaves it. A single tap shows a small
/// bar for timing and text size, which hides again after a few seconds.
struct FullscreenSubtitles: View {
    @ObservedObject var session: PlaybackSession
    @ObservedObject var preferences: Preferences
    let close: () -> Void

    @State private var showsControls = false
    /// Changes with every touch of the bar, which restarts its timer.
    @State private var lastTouch = 0
    @ScaledMetric private var scale: CGFloat = 1
    @Environment(\.accessibilityVoiceOverEnabled) private var isVoiceOverOn
    @Environment(\.accessibilitySwitchControlEnabled) private var isSwitchControlOn

    private static let secondsVisible = 4.0

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black.ignoresSafeArea()
            GeometryReader { screen in
                Text(session.cue)
                    .font(.system(size: size(in: screen.size), weight: .semibold))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 12)
            .contentShape(.rect)
            .onTapGesture(count: 2, perform: close)
            .onTapGesture {
                showsControls.toggle()
                lastTouch += 1
            }
            .accessibilityElement()
            .accessibilityLabel(session.cue.isEmpty ? tr("no_subtitle_here") : session.cue)
            .accessibilityHint(tr("fullscreen_exit_hint"))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(.default, close)
            .accessibilityAction(named: tr("fullscreen_show_controls")) { showsControls = true }
            .accessibilityIdentifier("fullscreen-subtitles")
            if showsControls { controls }
        }
        .accessibilityAction(.escape, close)
        .task(id: lastTouch) {
            // Finding the buttons takes longer with VoiceOver or a switch, so they stay.
            guard showsControls, !isVoiceOverOn, !isSwitchControlOn else { return }
            try? await Task.sleep(for: .seconds(Self.secondsVisible))
            if !Task.isCancelled { showsControls = false }
        }
    }

    /// The chosen size, smaller only when a long subtitle wouldn't fit.
    private func size(in space: CGSize) -> CGFloat {
        SubtitleFit.size(
            for: session.cue, wanted: CGFloat(preferences.subtitleSize) * scale, in: space)
    }

    private var controls: some View {
        let shift = preferences.subtitleShiftMs + session.subtitleShiftMs
        let track = tr("subtitles")
        return HStack(spacing: 4) {
            button(Image(systemName: "backward.fill"), tr("shift_earlier_description", track)) {
                move(to: Shift.moved(shift, by: Shift.step))
            }
            Text(Shift.describe(shift))
                .frame(minWidth: 110)
                .accessibilityLabel(tr("shift_value_description", track, Shift.describe(shift)))
            button(Image(systemName: "forward.fill"), tr("shift_later_description", track)) {
                move(to: Shift.moved(shift, by: -Shift.step))
            }
            Spacer().frame(width: 20)
            button(Text(verbatim: "A−"), tr("size_smaller")) { resize(larger: false) }
            Text(verbatim: "\(preferences.subtitleSize)")
                .frame(minWidth: 40)
                .accessibilityLabel(tr("subtitle_size_value", preferences.subtitleSize))
            button(Text(verbatim: "A+"), tr("size_larger")) { resize(larger: true) }
        }
        .font(.system(size: 15))
        .foregroundStyle(.white)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(.black.opacity(0.8), in: .capsule)
        .overlay { Capsule().strokeBorder(.white.opacity(0.27)) }
        .padding(.bottom, 8)
    }

    private func button(
        _ symbol: some View, _ label: String, _ action: @escaping () -> Void
    ) -> some View {
        Button {
            action()
            lastTouch += 1
        } label: {
            symbol.font(.system(size: 20)).frame(width: 48, height: 48)
                .contentShape(.rect)
        }
        .accessibilityLabel(label)
    }

    private func move(to total: Int) {
        session.setSubtitleShift(ms: total - preferences.subtitleShiftMs)
        Announcement.post(tr("shift_value_description", tr("subtitles"), Shift.describe(total)))
    }

    private func resize(larger: Bool) {
        preferences.subtitleSize = SubtitleSize.next(
            after: preferences.subtitleSize, larger: larger)
        Announcement.post(tr("subtitle_size_value", preferences.subtitleSize))
    }
}

/// Finds the text size at which a subtitle fits the screen without breaking a word.
enum SubtitleFit {
    static let smallest: CGFloat = 18

    static func size(for text: String, wanted: CGFloat, in space: CGSize) -> CGFloat {
        var size = wanted
        while size > smallest, !fits(text, size, space) { size -= 2 }
        return max(min(smallest, wanted), size)
    }

    private static func fits(_ text: String, _ size: CGFloat, _ space: CGSize) -> Bool {
        func measure(_ text: String, width: CGFloat) -> CGSize {
            (text as NSString).boundingRect(
                with: CGSize(width: width, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: [.font: UIFont.systemFont(ofSize: size, weight: .semibold)],
                context: nil
            ).size
        }
        let words = text.split(whereSeparator: \.isWhitespace)
        return words.allSatisfy {
            measure(String($0), width: .greatestFiniteMagnitude).width <= space.width
        } && measure(text, width: space.width).height <= space.height
    }
}
