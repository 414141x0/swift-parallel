// swift-tools-version: 6.4

import Foundation
import PackageDescription

let hasLocalSync = FileManager.default.fileExists(
    atPath: URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("swift-sync")
        .path
)

let settings: [SwiftSetting] = [
    .swiftLanguageMode(.v6),
    .strictMemorySafety(),
    .enableUpcomingFeature("InternalImportsByDefault"),
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
    .enableExperimentalFeature("Lifetimes"),
]

let package = Package(
    name: "swift-parallel",
    platforms: [.macOS("27.0"), .iOS("27.0"), .tvOS("27.0"), .watchOS("27.0"), .visionOS("27.0")],
    products: [.library(name: "Parallel", targets: ["Parallel"])],
    dependencies: [
        hasLocalSync
            ? .package(path: "../swift-sync")
            : .package(url: "https://github.com/414141x0/swift-sync.git", branch: "main"),
    ],
    targets: [
        // A header that says how large everything is, so that Swift needs no pointers.
        .systemLibrary(name: "CParallel"),
        .target(
            name: "Parallel",
            dependencies: ["CParallel", .product(name: "Sync", package: "swift-sync")],
            swiftSettings: settings + [.enableExperimentalFeature("SafeInteropWrappers")]
        ),
        .testTarget(name: "ParallelTests", dependencies: ["Parallel"], swiftSettings: settings),
    ]
)
