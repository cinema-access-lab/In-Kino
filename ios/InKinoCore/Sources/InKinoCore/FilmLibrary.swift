// SPDX-License-Identifier: Apache-2.0
import Foundation

/// A film version on the phone.
public struct InstalledFilm: Equatable, Identifiable, Sendable {
    public struct Track: Equatable, Codable, Sendable {
        public let kind: TrackKind
        public let language: String
        /// The file's name inside the film's folder.
        public let file: String
    }

    public let id: String
    public let publisher: String
    public let title: String
    public let label: String
    public let tracks: [Track]
    public let folder: URL

    /// The first track of a kind. A film can hold several, for example in different languages,
    /// but the player doesn't offer a choice yet.
    public func file(_ kind: TrackKind) -> URL? {
        tracks.first { $0.kind == kind }.map { folder.appendingPathComponent($0.file) }
    }
}

/// The downloaded films. Each is a folder, <publisher>/<version ID>, that only appears once all
/// its files have been downloaded and checked.
public final class FilmLibrary: Sendable {
    private struct Record: Codable {
        let versionID: String
        let title: String
        let label: String
        let tracks: [InstalledFilm.Track]
    }

    private static let recordName = "installed.json"
    private static let partialSuffix = ".partial"

    private let root: URL

    public init(root: URL) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        // Films can be downloaded again, so they don't belong in the phone's backup.
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var folder = root
        try folder.setResourceValues(values)
        self.root = root
    }

    private func folder(publisher: String, id: String) -> URL {
        root.appendingPathComponent(publisher, isDirectory: true)
            .appendingPathComponent(id, isDirectory: true)
    }

    public func film(for entry: CatalogEntry) -> InstalledFilm? {
        try? read(folder(publisher: entry.publisher, id: entry.id), publisher: entry.publisher)
    }

    /// All films, ordered by title. A damaged one doesn't hide the others.
    public func films() -> [InstalledFilm] {
        subfolders(of: root).flatMap { publisher in
            subfolders(of: publisher).compactMap {
                try? read($0, publisher: publisher.lastPathComponent)
            }
        }
        .sorted { ($0.title.lowercased(), $0.label) < ($1.title.lowercased(), $1.label) }
    }

    private func subfolders(of folder: URL) -> [URL] {
        let contents = try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.isDirectoryKey])
        return (contents ?? []).filter {
            (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                && !$0.lastPathComponent.hasSuffix(Self.partialSuffix)
        }
        // The listing may spell the path differently (/private/var), which would make the same film
        // look like another one.
        .map { folder.appendingPathComponent($0.lastPathComponent, isDirectory: true) }
    }

    private func read(_ folder: URL, publisher: String) throws -> InstalledFilm {
        let data = try Data(contentsOf: folder.appendingPathComponent(Self.recordName))
        let record = try JSONDecoder().decode(Record.self, from: data)
        let film = InstalledFilm(
            id: record.versionID, publisher: publisher, title: record.title, label: record.label,
            tracks: record.tracks, folder: folder)
        guard film.file(.fingerprint) != nil,
            film.tracks.allSatisfy({
                FileManager.default.fileExists(
                    atPath: folder.appendingPathComponent($0.file).path)
            })
        else { throw CatalogError.damagedPackage }
        return film
    }

    /// Downloads a film version. `progress` is told which file is being downloaded, from 1.
    public func install(
        _ entry: CatalogEntry, using client: CatalogClient,
        progress: @Sendable (_ file: Int, _ total: Int) async -> Void
    ) async throws {
        let assets = try entry.assets.get()
        let files = FileManager.default
        let ready = folder(publisher: entry.publisher, id: entry.id)
        let partial = ready.deletingLastPathComponent()
            .appendingPathComponent(entry.id + Self.partialSuffix)
        try? files.removeItem(at: partial)
        try files.createDirectory(at: partial, withIntermediateDirectories: true)
        do {
            var tracks: [InstalledFilm.Track] = []
            for (index, asset) in assets.enumerated() {
                await progress(index + 1, assets.count)
                let name = "\(asset.kind.rawValue)-\(index + 1).\(asset.fileExtension)"
                try await client.download(asset, to: partial.appendingPathComponent(name))
                tracks.append(.init(kind: asset.kind, language: asset.language, file: name))
            }
            let record = Record(
                versionID: entry.id, title: entry.title, label: entry.label, tracks: tracks)
            try JSONEncoder().encode(record)
                .write(to: partial.appendingPathComponent(Self.recordName))
            if files.fileExists(atPath: ready.path) { try files.removeItem(at: ready) }
            try files.moveItem(at: partial, to: ready)
        } catch {
            try? files.removeItem(at: partial)
            throw error
        }
    }
}
