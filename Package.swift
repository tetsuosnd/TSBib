// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "TSBib",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "TSBibCore", targets: ["TSBibCore"]),
        .executable(name: "tsbib", targets: ["tsbib"]),
    ],
    targets: [
        .target(name: "TSBibCore", linkerSettings: [.linkedLibrary("sqlite3")]),
        .executableTarget(name: "tsbib", dependencies: ["TSBibCore"]),
        // Needs Xcode: see Makefile.
        .executableTarget(name: "TSBibApp", dependencies: ["TSBibCore"]),
        .testTarget(name: "TSBibCoreTests", dependencies: ["TSBibCore", "tsbib"]),
    ]
)
