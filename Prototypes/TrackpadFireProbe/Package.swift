// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "TrackpadFireProbe",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "TrackpadFireProbe", targets: ["TrackpadFireProbe"])
    ],
    targets: [
        .executableTarget(name: "TrackpadFireProbe", path: "Sources/TrackpadFireProbe")
    ]
)
