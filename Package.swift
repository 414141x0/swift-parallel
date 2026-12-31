// swift-tools-version: 6.4

import PackageDescription

let settings: [SwiftSetting] = [
    .swiftLanguageMode(.v6), .strictMemorySafety(), .enableUpcomingFeature("InternalImportsByDefault"), .enableUpcomingFeature("NonisolatedNonsendingByDefault"), .enableExperimentalFeature("Lifetimes"),
]

let package = Package(
    name: "swift-parallel",
    platforms: [.macOS("27.0"), .iOS("27.0"), .tvOS("27.0"), .watchOS("27.0"), .visionOS("27.0")],
    products: [.library(name: "Parallel", targets: ["Parallel"])],
    dependencies: [.package(url: "https://github.com/414141x0/swift-sync.git", .upToNextMinor(from: "0.2.1"))],
    targets: [
        // Threads and how urgent they are, without pointers.
        .systemLibrary(name: "CParallel"),
        .target(name: "Parallel", dependencies: ["CParallel", .product(name: "Sync", package: "swift-sync")], swiftSettings: settings),
        .executableTarget(name: "ParallelBench", dependencies: ["Parallel"], swiftSettings: settings),
        .testTarget(name: "ParallelTests", dependencies: ["Parallel", .product(name: "Sync", package: "swift-sync")], swiftSettings: settings),
    ]
)
