// swift-tools-version:5.9
// SPDX-License-Identifier: Apache-2.0
import PackageDescription

let package = Package(
    name: "InKinoCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "InKinoCore", targets: ["InKinoCore"]),
        .library(name: "InKinoTestSupport", targets: ["InKinoTestSupport"]),
    ],
    targets: [
        .target(name: "InKinoCore"),
        // A generated soundtrack for tests; never part of the app.
        .target(name: "InKinoTestSupport", dependencies: ["InKinoCore"]),
        // Runs the matcher on real film excerpts, like demo/elephants-dream/AppMatcherCheck.java.
        .executableTarget(name: "inkino-match", dependencies: ["InKinoCore"]),
        .testTarget(
            name: "InKinoCoreTests",
            dependencies: ["InKinoCore", "InKinoTestSupport"]
        ),
    ]
)
