// SPDX-License-Identifier: Apache-2.0
import InKinoCore
import SwiftUI

/// The player screen: status, film position, audio description, and subtitles. It only shows the
/// session, which starts listening by itself and ends when this screen is left.
struct PlayerView: View {
    @ObservedObject var session: PlaybackSession
    @ObservedObject var preferences: Preferences
    @State private var isFullscreen = false
    @Environment(\.openURL) private var openURL

    var body: some View {
        ZStack {
            page
            if isFullscreen {
                FullscreenSubtitles(session: session, preferences: preferences) {
                    setFullscreen(false)
                }
            }
        }
        .toolbar(isFullscreen ? .hidden : .automatic, for: .navigationBar)
        .statusBarHidden(isFullscreen)
        .persistentSystemOverlays(isFullscreen ? .hidden : .automatic)
        .onChange(of: session.status) { _, status in Announcement.post(status) }
        .onChange(of: session.output) { _, _ in
            if session.hasDescription { Announcement.post(outputText) }
        }
        .onChange(of: session.cue) { _, cue in
            if preferences.announceSubtitles { Announcement.post(cue) }
        }
        .onDisappear { setFullscreen(false) }
    }

    private func setFullscreen(_ enabled: Bool) {
        guard enabled != isFullscreen else { return }
        isFullscreen = enabled
        // Someone reading subtitles doesn't touch the phone, so the screen must stay on.
        UIApplication.shared.isIdleTimerDisabled = enabled
        if enabled { ScreenOrientation.enterLandscape() } else { ScreenOrientation.restore() }
    }

    private var page: some View {
        Page(title: session.title ?? tr("home_manual_player")) {
            VStack(spacing: Theme.gap) {
                StatusPill(text: session.status, tone: session.tone)
                if session.needsPermission {
                    Button(tr("open_phone_settings")) {
                        openURL(URL(string: UIApplication.openSettingsURLString)!)
                    }
                    .buttonStyle(.primary)
                }
                Text(FilmTime.position(session.position))
                    .scaledFont(38, .semibold, design: .monospaced)
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                    .minimumScaleFactor(0.4)
                    .accessibilityLabel(spokenPosition)
                    .accessibilityHidden(session.position == nil)
                    .accessibilityAddTraits(.updatesFrequently)
            }
            .frame(maxWidth: .infinity)

            if session.hasDescription { description }
            if session.hasSubtitles { subtitles }
            if session.hasDescription || session.hasSubtitles {
                Text(tr("timing_player_help")).caption()
            }
            #if DEBUG
                DiagnosticsView(session: session)
            #endif
            Text(tr("player_footnote"))
                .scaledFont(14)
                .foregroundStyle(Theme.muted)
                .padding(.top, Theme.gap)
        }
        .accessibilityHidden(isFullscreen)
    }

    /// "12 minutes, 5 seconds" instead of digits and dots.
    private var spokenPosition: String {
        Duration.seconds(session.position ?? 0).formatted(
            .units(
                allowed: [.hours, .minutes, .seconds], width: .wide,
                fractionalPart: .hide(rounded: .down)))
    }

    private var outputText: String {
        session.output.map { tr("ad_plays_through", $0.displayName) }
            ?? tr("ad_connect_headphones")
    }

    @ViewBuilder
    private var description: some View {
        let isOn = session.isDescriptionEnabled
        Button(tr(isOn ? "ad_toggle_on" : "ad_toggle_off")) {
            session.setDescriptionEnabled(!isOn)
        }
        .buttonStyle(CinemaButtonStyle(primary: isOn))
        // VoiceOver reads it as a switch: "Audio description, on".
        .accessibilityRepresentation {
            Toggle(
                tr("audio_description"),
                isOn: Binding(get: { isOn }, set: { session.setDescriptionEnabled($0) }))
        }
        Text(outputText)
            .scaledFont(18)
            .foregroundStyle(session.output == nil ? Theme.warning : Theme.text)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
        ShiftControl(
            track: tr("audio_description"), baseMs: preferences.descriptionShiftMs,
            ownMs: Binding(
                get: { session.descriptionShiftMs }, set: { session.setDescriptionShift(ms: $0) }))
    }

    @ViewBuilder
    private var subtitles: some View {
        SectionHeading(tr("subtitles"))
        // The box keeps the standard size; the chosen size is for fullscreen.
        Text(session.cue)
            .scaledFont(CGFloat(SubtitleSize.standard), .semibold)
            .foregroundStyle(Theme.text)
            .multilineTextAlignment(.center)
            .padding(16)
            .frame(maxWidth: .infinity, minHeight: 142)
            .card()
            .contentShape(.rect)
            .onTapGesture(count: 2) { setFullscreen(true) }
            .accessibilityElement()
            .accessibilityLabel(session.cue.isEmpty ? tr("no_subtitle_here") : session.cue)
            .accessibilityHint(tr("subtitle_fullscreen_hint"))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { setFullscreen(true) }
        Text(tr("subtitle_hint")).caption()
        Button(tr("fullscreen_button")) { setFullscreen(true) }
            .buttonStyle(.secondary)
        ShiftControl(
            track: tr("subtitles"), baseMs: preferences.subtitleShiftMs,
            ownMs: Binding(
                get: { session.subtitleShiftMs }, set: { session.setSubtitleShift(ms: $0) }))
    }
}
