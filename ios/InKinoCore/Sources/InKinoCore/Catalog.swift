// SPDX-License-Identifier: Apache-2.0
import Foundation

/// What a track in a film package is for.
public enum TrackKind: String, Codable, Sendable {
    case fingerprint
    case audioDescription = "ad"
    case subtitles = "sdh"

    /// File types the app can use for this kind.
    var fileExtensions: Set<String> {
        switch self {
        case .fingerprint: return ["csref"]
        case .audioDescription: return ["m4a", "wav"]
        case .subtitles: return ["srt", "vtt"]
        }
    }
}

/// One downloadable file of a film version.
public struct CatalogAsset: Equatable, Sendable {
    public let id: String
    public let kind: TrackKind
    public let language: String
    public let fileExtension: String
    public let sha256: String
    public let bytes: Int64
    public let url: URL
}

/// One version of a film, as listed in a catalogue.
public struct CatalogEntry: Equatable, Identifiable, Sendable {
    public let id: String
    public let title: String
    public let label: String
    public let publisher: String
    public let kinds: Set<TrackKind>
    /// The files to download, or why this version can't be downloaded.
    public let assets: Result<[CatalogAsset], CatalogError>
}

public enum CatalogError: LocalizedError, Equatable {
    case unsupportedFormat
    case tooLarge
    case invalidIdentifier
    case invalidAsset
    case unsafeURL
    case invalidSize
    case duplicateFingerprint
    case duplicateTrack(TrackKind)
    case incomplete
    case sizeMismatch
    case checksumMismatch
    case damagedPackage

    public var errorDescription: String? {
        switch self {
        case .unsupportedFormat: return "Unsupported catalogue format"
        case .tooLarge: return "Catalogue too large"
        case .invalidIdentifier: return "Invalid package identifier"
        case .invalidAsset: return "Invalid asset type"
        case .unsafeURL: return "Unsafe asset URL"
        case .invalidSize: return "Invalid download size"
        case .duplicateFingerprint: return "Duplicate fingerprint"
        case .duplicateTrack(let kind):
            return "Multiple \(kind.rawValue) tracks not supported by this client"
        case .incomplete: return "Missing fingerprint or accessibility track"
        case .sizeMismatch: return "Download size mismatch"
        case .checksumMismatch: return "SHA-256 verification failed"
        case .damagedPackage: return "The downloaded files are damaged"
        }
    }
}

/// Reads one catalogue format. Later formats get their own implementation.
public protocol CatalogFormat: Sendable {
    /// Where the catalogue is, below the server's address.
    var path: String { get }
    func parse(_ data: Data, server: ServerAddress) throws -> [CatalogEntry]
}

/// The `in-kino.catalog.v1` format described in docs/architecture.md.
public struct CatalogV1: CatalogFormat {
    /// Version 1 doesn't say who published a film.
    public static let unknownPublisher = "unknown"

    public let path = "/api/catalog"
    private static let maxAssetBytes: Int64 = 800_000_000

    public init() {}

    private struct Document: Decodable {
        let schema: String
        let films: [Skippable<Film>]
    }

    private struct Film: Decodable {
        let title: String
        let versions: [Skippable<Version>]
    }

    private struct Version: Decodable {
        let id: String
        let label: String
        let assets: [Asset]
    }

    private struct Asset: Decodable {
        let id: String
        let kind: String
        let language: String?
        let sha256: String
        let bytes: Int64
        let filename: String
        let url: String
    }

    /// One malformed entry must not hide the others.
    private struct Skippable<Value: Decodable>: Decodable {
        let value: Value?

        init(from decoder: Decoder) throws {
            value = try? Value(from: decoder)
        }
    }

    public func parse(_ data: Data, server: ServerAddress) throws -> [CatalogEntry] {
        guard let document = try? JSONDecoder().decode(Document.self, from: data),
            document.schema == "in-kino.catalog.v1"
        else { throw CatalogError.unsupportedFormat }
        return document.films.compactMap(\.value).flatMap { film in
            film.versions.compactMap(\.value).map { version in
                CatalogEntry(
                    id: version.id, title: film.title, label: version.label,
                    publisher: Self.unknownPublisher,
                    kinds: Set(version.assets.compactMap { TrackKind(rawValue: $0.kind) }),
                    assets: Self.assets(of: version, server: server))
            }
        }
    }

    private static func assets(
        of version: Version, server: ServerAddress
    ) -> Result<[CatalogAsset], CatalogError> {
        do {
            guard isIdentifier(version.id, prefix: "ver") else {
                throw CatalogError.invalidIdentifier
            }
            var assets: [CatalogAsset] = []
            for asset in version.assets {
                let checked = try check(asset, server: server)
                if assets.contains(where: { $0.kind == checked.kind }) {
                    throw checked.kind == .fingerprint
                        ? CatalogError.duplicateFingerprint
                        : CatalogError.duplicateTrack(checked.kind)
                }
                assets.append(checked)
            }
            guard assets.contains(where: { $0.kind == .fingerprint }), assets.count > 1 else {
                throw CatalogError.incomplete
            }
            return .success(assets)
        } catch {
            return .failure(error as? CatalogError ?? .invalidAsset)
        }
    }

    private static func check(_ asset: Asset, server: ServerAddress) throws -> CatalogAsset {
        guard isIdentifier(asset.id, prefix: "asset") else { throw CatalogError.invalidIdentifier }
        let fileExtension = (asset.filename as NSString).pathExtension.lowercased()
        guard let kind = TrackKind(rawValue: asset.kind),
            kind.fileExtensions.contains(fileExtension)
        else { throw CatalogError.invalidAsset }
        // Files must come from the catalogue's own server.
        guard asset.url == "/api/assets/\(asset.id)/download" else { throw CatalogError.unsafeURL }
        guard (1...maxAssetBytes).contains(asset.bytes) else { throw CatalogError.invalidSize }
        return CatalogAsset(
            id: asset.id, kind: kind, language: asset.language ?? "",
            fileExtension: fileExtension, sha256: asset.sha256.lowercased(), bytes: asset.bytes,
            url: server.url(asset.url))
    }

    /// Identifiers become folder names, so nothing else may get through.
    private static func isIdentifier(_ id: String, prefix: String) -> Bool {
        id.range(of: "^\(prefix)_[0-9a-fA-F-]{36}\\z", options: .regularExpression) != nil
    }
}
