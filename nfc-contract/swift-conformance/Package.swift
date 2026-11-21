// swift-tools-version: 5.9
import PackageDescription

// Test-only harness for the Flint NFC S2 contract.
// NOT part of ios-app. No dependencies.
let package = Package(
    name: "FlintNfcContract",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "FlintNfcContract", targets: ["FlintNfcContract"]),
    ],
    targets: [
        .target(name: "FlintNfcContract", path: "Sources/FlintNfcContract"),
        .testTarget(
            name: "FlintNfcContractTests",
            dependencies: ["FlintNfcContract"],
            path: "Tests/FlintNfcContractTests"
        ),
    ]
)
