// SPDX-License-Identifier: Apache-2.0
import CryptoKit
import XCTest

@testable import InKinoCore

final class CatalogTests: XCTestCase {
    private static let versionID = "ver_00000000-0000-0000-0000-000000000001"
    private static let server = ServerAddress("https://films.example/in-kino")!
    private static let contents = ["fingerprint": Data("fp".utf8), "sdh": Data("subs".utf8)]

    private var folder: URL!

    override func setUp() {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        FakeServer.responses = [:]
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: Building a catalogue

    private func asset(_ kind: String, _ number: Int, file: String) -> [String: Any] {
        let data = Self.contents[kind] ?? Data("ad".utf8)
        let id = "asset_00000000-0000-0000-0000-00000000000\(number)"
        return [
            "id": id, "kind": kind, "language": "en", "revision": 1, "bytes": data.count,
            "filename": file, "url": "/api/assets/\(id)/download",
            "sha256": SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined(),
        ]
    }

    private func catalog(_ assets: [[String: Any]], id: String = versionID) -> Data {
        let version: [String: Any] = ["id": id, "label": "Cinema", "assets": assets]
        let films: [[String: Any]] = [
            ["title": "Broken"], ["title": "Film", "versions": [["id": "x"], version]],
        ]
        return try! JSONSerialization.data(
            withJSONObject: ["schema": "in-kino.catalog.v1", "films": films])
    }

    private func entry(_ assets: [[String: Any]], id: String = versionID) throws -> CatalogEntry {
        let entries = try CatalogV1().parse(catalog(assets, id: id), server: Self.server)
        XCTAssertEqual(entries.count, 1, "malformed entries are skipped")
        return entries[0]
    }

    private var goodAssets: [[String: Any]] {
        [asset("fingerprint", 1, file: "film.csref"), asset("sdh", 2, file: "sdh.SRT")]
    }

    // MARK: Parsing

    func testCatalogIsParsed() throws {
        let entry = try entry(goodAssets)
        XCTAssertEqual(entry.title, "Film")
        XCTAssertEqual(entry.kinds, [.fingerprint, .subtitles])
        let assets = try entry.assets.get()
        XCTAssertEqual(assets[1].fileExtension, "srt")
        XCTAssertEqual(
            assets[0].url.absoluteString,
            "https://films.example/in-kino/api/assets/"
                + "asset_00000000-0000-0000-0000-000000000001/download")
    }

    func testOtherFormatsAreRejected() {
        for text in ["", "{}", #"{"schema": "in-kino.catalog.v9", "films": []}"#] {
            XCTAssertThrowsError(try CatalogV1().parse(Data(text.utf8), server: Self.server))
        }
    }

    func testUnsafeAssetsCannotBeDownloaded() throws {
        func failure(
            _ assets: [[String: Any]], id: String = CatalogTests.versionID
        ) throws -> CatalogError? {
            guard case .failure(let error) = try entry(assets, id: id).assets else { return nil }
            return error
        }
        func changed(_ key: String, _ value: Any) -> [[String: Any]] {
            var assets = goodAssets
            assets[1][key] = value
            return assets
        }
        XCTAssertNil(try failure(goodAssets))
        XCTAssertEqual(try failure(goodAssets, id: "../../x"), .invalidIdentifier)
        XCTAssertEqual(try failure(changed("id", "asset_../../x")), .invalidIdentifier)
        XCTAssertEqual(try failure(changed("url", "https://evil.example/x")), .unsafeURL)
        XCTAssertEqual(try failure(changed("filename", "subs.exe")), .invalidAsset)
        XCTAssertEqual(try failure(changed("bytes", 0)), .invalidSize)
        XCTAssertEqual(try failure(changed("bytes", 900_000_000)), .invalidSize)
        XCTAssertEqual(try failure([goodAssets[0]]), .incomplete)
        XCTAssertEqual(try failure([goodAssets[1]]), .incomplete)
        XCTAssertEqual(try failure(goodAssets + [goodAssets[0]]), .duplicateFingerprint)
        XCTAssertEqual(try failure(goodAssets + [goodAssets[1]]), .duplicateTrack(.subtitles))
    }

    func testServerAddresses() {
        for good in [
            "https://example.org", "http://192.168.1.4:8765", "https://example.org/a/b-c/",
            " https://example.org ",
        ] {
            XCTAssertNotNil(ServerAddress(good), good)
        }
        for bad in [
            "", "example.org", "ftp://example.org", "https://", "https://user:pw@example.org",
            "https://example.org/?q=1", "https://example.org/#x", "https://example.org/a/../b",
            "https://example.org/a%20b", "https://example.org:99999",
        ] {
            XCTAssertNil(ServerAddress(bad), bad)
        }
        XCTAssertEqual(ServerAddress("https://example.org/x//")?.text, "https://example.org/x")
    }

    func testConnectionProblems() {
        XCTAssertEqual(ConnectionProblem(HTTPStatusError(code: 404)), .notFound)
        XCTAssertEqual(ConnectionProblem(HTTPStatusError(code: 500)), .httpError(500))
        XCTAssertEqual(ConnectionProblem(URLError(.timedOut)), .timeout)
        XCTAssertEqual(ConnectionProblem(URLError(.cannotFindHost)), .unknownHost)
        XCTAssertEqual(ConnectionProblem(URLError(.cannotConnectToHost)), .noServer)
        XCTAssertEqual(
            ConnectionProblem(URLError(.appTransportSecurityRequiresSecureConnection)),
            .httpsRequired)
        XCTAssertEqual(ConnectionProblem(URLError(.secureConnectionFailed)), .secureConnection)
        XCTAssertEqual(ConnectionProblem(CatalogError.tooLarge), .other)
    }

    // MARK: Downloading

    private func client() -> CatalogClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FakeServer.self]
        return CatalogClient(configuration: configuration)
    }

    private func serve(_ assets: [[String: Any]]) {
        let base = "/in-kino/api"
        FakeServer.responses["\(base)/catalog"] = (200, catalog(assets))
        for asset in assets {
            FakeServer.responses["/in-kino\(asset["url"]!)"] = (
                200, Self.contents[asset["kind"] as! String]!
            )
        }
    }

    func testFilmIsDownloadedAndListed() async throws {
        serve(goodAssets)
        let library = try FilmLibrary(root: folder)
        let entry = try await client().entries(of: Self.server)[0]
        XCTAssertNil(library.film(for: entry))
        let steps = Steps()
        try await library.install(entry, using: client()) { await steps.add($0, $1) }
        let seen = await steps.seen
        XCTAssertEqual(seen, ["1/2", "2/2"])

        let film = try XCTUnwrap(library.film(for: entry))
        XCTAssertEqual(library.films(), [film])
        XCTAssertEqual(film.title, "Film")
        XCTAssertNil(film.file(.audioDescription))
        XCTAssertEqual(
            try Data(contentsOf: XCTUnwrap(film.file(.subtitles))), Self.contents["sdh"])
        // Downloading again replaces the film.
        try await library.install(entry, using: client()) { _, _ in }
        XCTAssertEqual(library.films().count, 1)
    }

    func testDamagedDownloadsLeaveNothingBehind() async throws {
        let library = try FilmLibrary(root: folder)
        let wrongContents: [(Int, Data, String)] = [
            (200, Data("SUBS".utf8), "checksum"), (200, Data("sub".utf8), "too short"),
            (200, Data("subs and more".utf8), "too long"), (404, Data(), "missing"),
            (302, Data(), "redirect"),
        ]
        for (status, data, reason) in wrongContents {
            serve(goodAssets)
            FakeServer.responses["/in-kino\(goodAssets[1]["url"]!)"] = (status, data)
            let entry = try await client().entries(of: Self.server)[0]
            do {
                try await library.install(entry, using: client()) { _, _ in }
                XCTFail("\(reason) should fail")
            } catch {}
            XCTAssertEqual(library.films(), [], reason)
            XCTAssertNil(library.film(for: entry), reason)
        }
    }

    func testMissingCatalogIsReported() async {
        do {
            _ = try await client().entries(of: Self.server)
            XCTFail("should fail")
        } catch {
            XCTAssertEqual(ConnectionProblem(error), .notFound)
        }
    }
}

private actor Steps {
    private(set) var seen: [String] = []

    func add(_ file: Int, _ total: Int) {
        seen.append("\(file)/\(total)")
    }
}

/// Answers requests from a dictionary instead of the network.
private final class FakeServer: URLProtocol {
    static var responses: [String: (Int, Data)] = [:]

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let (status, data) = Self.responses[request.url!.path] ?? (404, Data())
        let response = HTTPURLResponse(
            url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
}
