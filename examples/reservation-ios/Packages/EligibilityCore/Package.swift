// swift-tools-version: 6.0
import PackageDescription

let swiftSettings: [SwiftSetting] = [
    .enableUpcomingFeature("ExistentialAny"),
    .enableUpcomingFeature("InternalImportsByDefault"),
    .enableUpcomingFeature("MemberImportVisibility"),
]

let package = Package(
    name: "EligibilityCore",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [.library(name: "EligibilityCore", targets: ["EligibilityCore"])],
    // 基盤は Packages/DCAFoundation（foundation/swift へのリンク）から取り込む。実クリック試験の負例（Tools/ui-action）は
    // この例のディレクトリだけをコピーするので、相対パスで例の外を指すとコピー先で解決できない。リンクはコピー時に実体になる。
    dependencies: [.package(path: "../Kernel"), .package(path: "../DCAFoundation")],
    targets: [
        .target(
            name: "EligibilityCore",
            dependencies: [
                .product(name: "Kernel", package: "Kernel"),
                .product(name: "DCAFoundation", package: "DCAFoundation"),
            ],
            swiftSettings: swiftSettings
        ),
        .testTarget(
            name: "EligibilityCoreTests",
            dependencies: [
                "EligibilityCore",
                .product(name: "Kernel", package: "Kernel"),
                .product(name: "KernelTestSupport", package: "Kernel"),
                .product(name: "DCAFoundation", package: "DCAFoundation"),
            ],
            swiftSettings: swiftSettings
        ),
    ]
)
