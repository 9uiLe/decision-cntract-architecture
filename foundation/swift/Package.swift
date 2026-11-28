// swift-tools-version: 6.0
import PackageDescription

let swiftSettings: [SwiftSetting] = [
    .enableUpcomingFeature("ExistentialAny"),
    .enableUpcomingFeature("InternalImportsByDefault"),
    .enableUpcomingFeature("MemberImportVisibility"),
]

let package = Package(
    name: "DCAFoundation",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [.library(name: "DCAFoundation", targets: ["DCAFoundation"])],
    targets: [
        .target(name: "DCAFoundation", swiftSettings: swiftSettings),
        .testTarget(name: "DCAFoundationTests", dependencies: ["DCAFoundation"], swiftSettings: swiftSettings),
    ]
)
