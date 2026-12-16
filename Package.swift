// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Picnic",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "PicnicCore"),
        .executableTarget(name: "Picnic", dependencies: ["PicnicCore"]),
        .testTarget(name: "PicnicCoreTests", dependencies: ["PicnicCore", "Picnic"])
    ]
)
