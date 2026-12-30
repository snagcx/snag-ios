// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Snag",
    platforms: [
        .iOS(.v15),
        .macOS(.v12), // only so `swift test` can run the non-UI core on a Mac
    ],
    products: [
        .library(name: "Snag", targets: ["Snag"]),
        // Ad context for forwarding events to Meta / TikTok (tracking under Apple's definition; own privacy manifest).
        .library(name: "SnagAds", targets: ["SnagAds"]),
    ],
    targets: [
        .target(name: "Snag", path: "Sources/Snag",
                resources: [.copy("PrivacyInfo.xcprivacy"), .copy("Resources/skan_default_schema.json")]),
        .target(name: "SnagAds", dependencies: ["Snag"], path: "Sources/SnagAds",
                resources: [.copy("PrivacyInfo.xcprivacy")]),
        .testTarget(name: "SnagTests", dependencies: ["Snag"], path: "Tests/SnagTests",
                    resources: [.copy("Resources/skan_test_vectors.json"), .copy("Resources/skan_game_test_vectors.json")]),
        .testTarget(name: "SnagAdsTests", dependencies: ["SnagAds", "Snag"], path: "Tests/SnagAdsTests"),
    ]
)
