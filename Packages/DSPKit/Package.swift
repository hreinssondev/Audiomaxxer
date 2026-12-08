// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "DSPKit",
    platforms: [.iOS("27.0"), .macOS(.v15)],
    products: [.library(name: "DSPKit", targets: ["DSPKit"])],
    targets: [
        .target(name: "DSPCore", cSettings: [.unsafeFlags(["-O3", "-ffp-contract=fast"])]),
        .target(name: "DSPKit", dependencies: ["DSPCore"]),
        .testTarget(name: "DSPKitTests", dependencies: ["DSPKit", "DSPCore"]),
    ],
    swiftLanguageModes: [.v5]
)
