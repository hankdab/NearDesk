// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "NearDeskKit",
    platforms: [.macOS("15.2"), .iOS(.v17)],
    products: [.library(name: "NearDeskKit", targets: ["NearDeskKit"])],
    dependencies: [
        .package(url: "https://github.com/apple/swift-certificates.git", exact: "1.23.1")
    ],
    targets: [
        .target(name: "NearDeskKit", dependencies: [
            .product(name: "X509", package: "swift-certificates")
        ]),
        .executableTarget(name: "NearDeskProbe", dependencies: ["NearDeskKit"]),
        .testTarget(name: "NearDeskKitTests", dependencies: ["NearDeskKit"])
    ]
)
