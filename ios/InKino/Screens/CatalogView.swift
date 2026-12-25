// SPDX-License-Identifier: Apache-2.0
import InKinoCore
import SwiftUI

/// Browses a catalogue server and downloads films from it. No accounts.
struct CatalogView: View {
    @EnvironmentObject private var model: AppModel
    @State private var message = tr("catalogue_intro")
    @State private var entries: [CatalogEntry] = []
    @State private var installed: Set<String> = []
    @State private var loadedServer: String?
    @State private var search = ""
    @State private var isBusy = false

    private var server: String { model.preferences.server }

    private var shown: [CatalogEntry] {
        let wanted = search.trimmingCharacters(in: .whitespaces)
        return wanted.isEmpty
            ? entries : entries.filter { $0.title.localizedCaseInsensitiveContains(wanted) }
    }

    var body: some View {
        Page(title: tr("home_online_catalogue")) {
            Text(message).caption()
            if server.isEmpty {
                // Without a server, offer something to try.
                Button(tr("use_demo_catalogue")) {
                    model.preferences.server = ServerAddress.demo.text
                    Task { await load() }
                }
                .buttonStyle(.primary)
                settingsButton
            } else {
                CinemaTextField(
                    placeholder: tr("search_hint"), label: tr("search_description"), text: $search
                )
                .submitLabel(.search)
                HStack(spacing: Theme.gap) {
                    Button(tr("refresh")) { Task { await load() } }
                        .buttonStyle(.secondary)
                        .accessibilityLabel(tr("refresh_description"))
                    settingsButton
                }
                .fixedSize(horizontal: false, vertical: true)
                SectionHeading(tr("available_films"))
                ForEach(shown) { entry in row(entry) }
                if shown.isEmpty {
                    EmptyMessage(
                        text: tr(entries.isEmpty ? "catalogue_empty" : "catalogue_no_match"))
                }
            }
        }
        .onChange(of: message) { _, text in Announcement.post(text) }
        .onAppear {
            updateInstalled()
            if server.isEmpty {
                message = tr("set_server_first")
            } else if server != loadedServer {
                Task { await load() }
            }
        }
    }

    private var settingsButton: some View {
        Button(tr("server_settings")) { model.path.append(.settings) }
            .buttonStyle(.secondary)
    }

    private func row(_ entry: CatalogEntry) -> some View {
        let isInstalled = installed.contains(entry.id)
        let detail = [entry.label, tracks(entry)].filter { !$0.isEmpty }
            .joined(separator: " · ")
        return Button {
            if let film = model.library.film(for: entry) {
                model.open(film)
            } else {
                Task { await download(entry) }
            }
        } label: {
            FilmRow(
                title: entry.title, detail: detail,
                status: tr(isInstalled ? "status_on_phone" : "status_download"),
                isHighlighted: !isInstalled)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(
            tr(
                isInstalled ? "catalogue_row_installed" : "catalogue_row_download", entry.title,
                detail))
    }

    private func tracks(_ entry: CatalogEntry) -> String {
        [
            entry.kinds.contains(.audioDescription) ? tr("audio_description") : nil,
            entry.kinds.contains(.subtitles) ? tr("subtitles") : nil,
        ]
        .compactMap { $0 }.joined(separator: " · ")
    }

    private func updateInstalled() {
        installed = Set(entries.filter { model.library.film(for: $0) != nil }.map(\.id))
    }

    private func load() async {
        guard !isBusy else { return }
        let address = server
        guard let server = ServerAddress(address) else {
            message = tr("error_server_address")
            return
        }
        isBusy = true
        defer { isBusy = false }
        message = tr("loading_catalogue")
        do {
            entries = try await model.client.entries(of: server)
            loadedServer = address
            updateInstalled()
            message = tr("films_available", entries.count)
        } catch {
            message = tr("catalogue_error", explain(error))
        }
    }

    private func download(_ entry: CatalogEntry) async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        // A phone that locks itself in the middle would stop the download.
        UIApplication.shared.isIdleTimerDisabled = true
        defer { UIApplication.shared.isIdleTimerDisabled = false }
        message = tr("preparing_download")
        do {
            try await model.library.install(entry, using: model.client) { file, total in
                await MainActor.run { message = tr("downloading_asset", file, total) }
            }
            updateInstalled()
            message = tr("download_complete")
        } catch {
            message = tr("download_failed", explain(error))
        }
    }

    /// A sentence the user can act on, instead of the error's internal message.
    private func explain(_ error: Error) -> String {
        switch ConnectionProblem(error) {
        case .noServer: return tr("error_no_server")
        case .timeout: return tr("error_timeout")
        case .unknownHost: return tr("error_unknown_host")
        case .notFound: return tr("error_not_a_catalogue")
        case .httpError(let code): return tr("error_http", code)
        case .httpsRequired: return tr("error_https_required")
        case .secureConnection: return tr("error_secure_connection")
        case .other: return error.localizedDescription
        }
    }
}

/// A single-line text field in the app's style.
struct CinemaTextField: View {
    let placeholder: String
    let label: String
    @Binding var text: String
    @FocusState private var isFocused: Bool

    var body: some View {
        TextField(
            "", text: $text, prompt: Text(verbatim: placeholder).foregroundStyle(Theme.muted)
        )
        .focused($isFocused)
        .scaledFont(18)
        .foregroundStyle(Theme.text)
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(minHeight: 56)
        .background(Theme.surface, in: .rect(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(isFocused ? Theme.accent : Theme.border, lineWidth: isFocused ? 2 : 1)
        }
        .contentShape(.rect)
        .onTapGesture { isFocused = true }
        .accessibilityLabel(label)
    }
}
