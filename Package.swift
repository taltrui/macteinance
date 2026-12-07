// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Macteinance",
    platforms: [.macOS(.v26)],
    targets: [
        .target(name: "MacteinanceCore"),
        .executableTarget(name: "Macteinance", dependencies: ["MacteinanceCore"]),
        .testTarget(name: "MacteinanceTests", dependencies: ["MacteinanceCore", "Macteinance"]),
    ]
)
