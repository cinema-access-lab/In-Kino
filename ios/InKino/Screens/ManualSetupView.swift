// SPDX-License-Identifier: Apache-2.0
import AVFoundation
import InKinoCore
import SwiftUI
import UniformTypeIdentifiers

/// Manual mode: choose a fingerprint, audio description, and subtitles, check each file, and only
/// then open the player.
struct ManualSetupView: View {
    @EnvironmentObject private var model: AppModel
    @StateObject private var setup = ManualSetup()
    @State private var choosing: TrackKind?
    @State private var isChoosing = false

    var body: some View {
        Page(title: tr("home_manual_player")) {
            Text(tr("manual_intro")).bodyText()
            slot(.fingerprint, "manual_fingerprint")
            slot(.audioDescription, "manual_ad")
            slot(.subtitles, "manual_sdh")
            ForEach(setup.warnings, id: \.self) { warning in
                Text(warning).scaledFont(17).foregroundStyle(Theme.warning)
            }
            Spacer(minLength: Theme.gap)
            Button(tr("manual_continue")) {
                if let files = setup.files { model.open(files) }
            }
            .buttonStyle(.primary)
            .disabled(setup.files == nil)
        }
        .fileImporter(
            isPresented: $isChoosing,
            allowedContentTypes: choosing == .audioDescription ? [.audio] : [.item]
        ) { result in
            if let choosing, case .success(let file) = result {
                Task { await setup.choose(file, as: choosing) }
            }
        }
        .onChange(of: setup.warnings) { _, warnings in
            Announcement.post(warnings.joined(separator: " "))
        }
    }

    @ViewBuilder
    private func slot(_ kind: TrackKind, _ label: String) -> some View {
        let state = setup.slots[kind]
        SectionHeading(tr(label))
        Text(state?.message ?? tr("manual_not_chosen"))
            .scaledFont(17)
            .foregroundStyle(
                state?.isError == true
                    ? Theme.error : state?.file == nil ? Theme.muted : Theme.text)
        Button(tr("manual_choose")) {
            choosing = kind
            isChoosing = true
        }
        .buttonStyle(.secondary)
        .accessibilityLabel(tr("manual_choose_description", tr(label)))
    }
}

/// The chosen files and what checking them found.
@MainActor
final class ManualSetup: ObservableObject {
    struct Slot {
        var message: String
        var isError = false
        /// The app's own copy, once it has been checked.
        var file: URL?
        var duration = 0.0
        fileprivate var attempt = UUID()
    }

    /// Tracks that differ from the film by more than this are probably for another cut.
    private static let mismatchSeconds = 60.0

    @Published private(set) var slots: [TrackKind: Slot] = [:]
    private let folder = FileManager.default.temporaryDirectory
        .appending(path: "manual-\(UUID().uuidString)")

    deinit {
        // The player opens these files when it starts and keeps them open.
        try? FileManager.default.removeItem(at: folder)
    }

    /// Set once there is a fingerprint and at least one track.
    var files: FilmFiles? {
        guard let fingerprint = slots[.fingerprint]?.file else { return nil }
        let description = slots[.audioDescription]?.file
        let subtitles = slots[.subtitles]?.file
        guard description != nil || subtitles != nil else { return nil }
        return FilmFiles(
            title: nil, fingerprint: fingerprint, audioDescription: description,
            subtitles: subtitles)
    }

    /// Different lengths only cause a warning.
    var warnings: [String] {
        guard let film = slots[.fingerprint], film.file != nil else { return [] }
        var warnings: [String] = []
        if let track = slots[.audioDescription], track.file != nil,
            abs(track.duration - film.duration) > Self.mismatchSeconds
        {
            warnings.append(
                tr(
                    "manual_ad_length_warning", FilmTime.length(track.duration),
                    FilmTime.length(film.duration)))
        }
        if let track = slots[.subtitles], track.file != nil,
            track.duration > film.duration + Self.mismatchSeconds
        {
            warnings.append(tr("manual_sdh_length_warning", FilmTime.length(film.duration)))
        }
        return warnings
    }

    /// Copies the file, because access to the original ends with the file picker, and checks it.
    func choose(_ original: URL, as kind: TrackKind) async {
        let name = original.lastPathComponent
        let slot = Slot(message: tr("manual_checking", name))
        slots[kind] = slot
        let copy = folder.appending(path: "\(slot.attempt).\(original.pathExtension)")
        let result = await Task.detached { [folder] in
            Result { () throws -> (String, Double) in
                let isScoped = original.startAccessingSecurityScopedResource()
                defer { if isScoped { original.stopAccessingSecurityScopedResource() } }
                let files = FileManager.default
                try files.createDirectory(at: folder, withIntermediateDirectories: true)
                try files.copyItem(at: original, to: copy)
                return try Self.check(copy, kind: kind, name: name)
            }
        }.value
        // Another file may have been chosen in the meantime.
        guard slots[kind]?.attempt == slot.attempt else { return }
        var checked = slot
        switch result {
        case .success(let (message, duration)):
            checked.message = message
            checked.duration = duration
            checked.file = copy
        case .failure(let error):
            checked.message = tr("manual_file_error", name, error.localizedDescription)
            checked.isError = true
        }
        slots[kind] = checked
        Announcement.post(checked.message)
    }

    private struct NotAudio: LocalizedError {
        var errorDescription: String? { tr("manual_not_audio") }
    }

    /// What the file contains, and its length in seconds.
    private nonisolated static func check(
        _ file: URL, kind: TrackKind, name: String
    ) throws -> (String, Double) {
        switch kind {
        case .fingerprint:
            let duration = try FingerprintReference(contentsOf: file).durationSeconds
            return (tr("manual_fingerprint_ok", name, FilmTime.length(duration)), duration)
        case .audioDescription:
            // Opened the same way as in the player.
            guard let player = try? AVAudioPlayer(contentsOf: file), player.duration > 0 else {
                throw NotAudio()
            }
            return (tr("manual_ad_ok", name, FilmTime.length(player.duration)), player.duration)
        case .subtitles:
            let cues = try SubtitleTimeline(contentsOf: file).cues
            let duration = Double(cues.last?.endMs ?? 0) / 1000
            return (
                tr("manual_sdh_ok", name, cues.count, FilmTime.length(duration)), duration
            )
        }
    }
}
