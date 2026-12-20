// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "hanko",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Hanko", targets: ["Hanko"]),
        .library(name: "HankoKit", targets: ["HankoKit"]),
    ],
    targets: [
        .target(name: "HankoKit"),
        .executableTarget(name: "Hanko", dependencies: ["HankoKit"]),
        .testTarget(name: "HankoKitTests", dependencies: ["HankoKit"], resources: [.copy("Fixtures")]),
    ]
)
