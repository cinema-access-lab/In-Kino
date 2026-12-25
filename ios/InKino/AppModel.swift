// SPDX-License-Identifier: Apache-2.0
import Foundation
import InKinoCore

enum Screen: Hashable {
    case library, catalog, manualSetup, settings, about, player
}

/// What the screens share: where the user is, the settings, the downloaded films, and the running
/// film session. The session lives here rather than in the player screen, so it carries on
/// whatever happens to the screen, and ends when the user leaves the player.
@MainActor
final class AppModel: ObservableObject {
    @Published var path: [Screen] = [] {
        didSet {
            if !path.contains(.player) { endSession() }
        }
    }
    @Published private(set) var session: PlaybackSession?

    let preferences = Preferences()
    let library: FilmLibrary
    let client = CatalogClient()

    init() {
        let folder = URL.applicationSupportDirectory.appending(path: "packages")
        do {
            library = try FilmLibrary(root: folder)
        } catch {
            // Without its own storage folder, the app can't do anything useful.
            fatalError("Cannot create \(folder.path): \(error)")
        }
        #if DEBUG
            TestFilm.installIfRequested(in: folder)
        #endif
    }

    func open(_ film: InstalledFilm) {
        guard let fingerprint = film.file(.fingerprint) else { return }
        open(
            FilmFiles(
                title: film.title, fingerprint: fingerprint,
                audioDescription: film.file(.audioDescription), subtitles: film.file(.subtitles)))
    }

    func open(_ files: FilmFiles) {
        endSession()
        let session = PlaybackSession(files: files, preferences: preferences)
        self.session = session
        path.append(.player)
        session.begin()
    }

    private func endSession() {
        session?.end()
        session = nil
    }
}
