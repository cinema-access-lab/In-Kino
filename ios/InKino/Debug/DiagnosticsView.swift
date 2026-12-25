// SPDX-License-Identifier: Apache-2.0
#if DEBUG
    import SwiftUI

    /// Shows what matching, the clock, and the audio route are doing. Only in debug builds, and
    /// always in English.
    struct DiagnosticsView: View {
        @ObservedObject var session: PlaybackSession
        @State private var isOpen = false
        @State private var position = "60"

        private var seconds: Double? {
            Double(position.trimmingCharacters(in: .whitespaces).replacing(",", with: "."))
        }

        var body: some View {
            Button(tr(isOpen ? "hide_advanced" : "show_advanced")) { isOpen.toggle() }
                .buttonStyle(.secondary)
                .padding(.top, Theme.gap)
            if isOpen {
                SectionHeading("Diagnostics")
                Text(session.diagnostics.audio).caption().textSelection(.enabled)
                Text(session.diagnostics.match).caption()
                Text(session.diagnostics.clock).caption()
                Text("Description: \(session.diagnostics.description)")
                    .scaledFont(17, .medium).foregroundStyle(Theme.accent)
                CinemaTextField(
                    placeholder: "60", label: "Test position in seconds", text: $position
                )
                .keyboardType(.decimalPad)
                Button(
                    session.diagnostics.isTestingDescription
                        ? "Stop the test" : "Test description (10 seconds)"
                ) {
                    if session.diagnostics.isTestingDescription {
                        session.endDescriptionTest("Test stopped")
                    } else if let seconds {
                        session.startDescriptionTest(at: seconds)
                    }
                }
                .buttonStyle(.secondary)
                Button("Start or stop listening") {
                    if session.isListening {
                        session.stopListening()
                    } else {
                        Task { await session.listen() }
                    }
                }
                .buttonStyle(.secondary)
                Button("Preview subtitles at test position") {
                    if let seconds { session.previewSubtitle(at: seconds) }
                }
                .buttonStyle(.secondary)
                ShareLink("Export test log (CSV)", item: session.log)
                    .buttonStyle(.secondary)
            }
        }
    }
#endif
