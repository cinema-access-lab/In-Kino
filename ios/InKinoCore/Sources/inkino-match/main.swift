// SPDX-License-Identifier: Apache-2.0
import Foundation
import InKinoCore

// Runs the app's matcher on excerpts of the real film against the fingerprint made by the Python
// publisher. Usage: inkino-match DIR, where DIR holds film.csref and excerpt-SECONDS.s16 files
// (raw 16-bit little-endian mono PCM at 11025 Hz).

let folder = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? ".")
let matcher = LandmarkMatcher(
    reference: try FingerprintReference(
        contentsOf: folder.appendingPathComponent("film.csref")))
let excerpts = try FileManager.default
    .contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
    .compactMap { file -> (start: Int, file: URL)? in
        let name = file.deletingPathExtension().lastPathComponent
        guard file.pathExtension == "s16", name.hasPrefix("excerpt-"),
            let start = Int(name.dropFirst("excerpt-".count))
        else { return nil }
        return (start, file)
    }
    .sorted { $0.start < $1.start }

var failures = excerpts.isEmpty ? 1 : 0
for excerpt in excerpts {
    let samples = try Data(contentsOf: excerpt.file).withUnsafeBytes { bytes in
        bytes.bindMemory(to: Int16.self).map { Float(Int16(littleEndian: $0)) / 32768 }
    }
    let result = matcher.match(LandmarkExtractor.extract(samples))
    let ok = result.matched && abs(result.queryStartSeconds - Double(excerpt.start)) < 0.35
    if !ok { failures += 1 }
    let found = result.matched ? String(format: "%.3fs", result.queryStartSeconds) : "no match"
    print(
        "  iPhone matcher, excerpt at \(excerpt.start)s -> \(found)",
        "(\(ok ? "ok" : "FAILED"), \(result.bestVotes) votes)")
}
if excerpts.isEmpty { print("No excerpts found in \(folder.path)") }
exit(failures == 0 ? 0 : 1)
