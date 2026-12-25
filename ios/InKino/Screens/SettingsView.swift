// SPDX-License-Identifier: Apache-2.0
import InKinoCore
import SwiftUI

/// The user's settings. Changes apply at once; the server address is only kept when it is valid.
struct SettingsView: View {
    @ObservedObject var preferences: Preferences
    @State private var server = ""
    @State private var isServerValid = true

    var body: some View {
        Page(title: tr("settings_title")) {
            SectionHeading(tr("settings_server_heading"))
            CinemaTextField(
                placeholder: "https://catalogue.example.org",
                label: tr("settings_server_description"), text: $server
            )
            .keyboardType(.URL)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .submitLabel(.done)
            .onChange(of: server) { _, text in saveServer(text) }
            if !isServerValid {
                Text(tr("error_server_address")).scaledFont(15).foregroundStyle(Theme.error)
            }
            Text(tr("settings_server_help")).caption()
            Button(tr("use_demo_catalogue")) { server = ServerAddress.demo.text }
                .buttonStyle(.secondary)

            subtitleSettings

            SectionHeading(tr("timing_heading"))
            Text(tr("timing_settings_help")).caption()
            ShiftControl(track: tr("audio_description"), ownMs: $preferences.descriptionShiftMs)
            ShiftControl(track: tr("subtitles"), ownMs: $preferences.subtitleShiftMs)

            SectionHeading(tr("settings_feedback_heading"))
            Toggle(tr("settings_vibrate"), isOn: $preferences.vibrateOnLock)
                .toggleStyle(CinemaToggleStyle())
            Text(tr("settings_vibrate_help")).caption()
        }
        .onAppear { server = preferences.server }
    }

    @ViewBuilder
    private var subtitleSettings: some View {
        SectionHeading(tr("subtitles"))
        // The buttons come before the preview, so they stay in reach when the preview is huge.
        HStack(spacing: Theme.gap) {
            Button("A−") { resize(larger: false) }
                .buttonStyle(.secondary)
                .accessibilityLabel(tr("size_smaller"))
            Button("A+") { resize(larger: true) }
                .buttonStyle(.secondary)
                .accessibilityLabel(tr("size_larger"))
        }
        Text(tr("settings_text_size", preferences.subtitleSize))
            .caption()
            .frame(maxWidth: .infinity)
        Text(tr("settings_subtitle_preview"))
            .scaledFont(CGFloat(preferences.subtitleSize), .semibold)
            .foregroundStyle(Theme.text)
            .multilineTextAlignment(.center)
            .padding(16)
            .frame(maxWidth: .infinity, minHeight: 140)
            .card()
            .accessibilityHidden(true)
        Toggle(tr("settings_announce"), isOn: $preferences.announceSubtitles)
            .toggleStyle(CinemaToggleStyle())
        Text(tr("settings_announce_help")).caption()
    }

    private func saveServer(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let address = ServerAddress(trimmed)
        // An empty address is fine: films on the phone need no server.
        isServerValid = trimmed.isEmpty || address != nil
        if isServerValid { preferences.server = address?.text ?? "" }
    }

    private func resize(larger: Bool) {
        preferences.subtitleSize = SubtitleSize.next(
            after: preferences.subtitleSize, larger: larger)
        Announcement.post(tr("settings_text_size", preferences.subtitleSize))
    }
}

struct CinemaToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Toggle(configuration)
            .toggleStyle(.switch)
            .tint(Theme.accent)
            .bodyText()
            .frame(minHeight: 56)
    }
}
