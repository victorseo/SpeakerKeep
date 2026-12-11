// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SpeakerKeep",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "SpeakerKeep", targets: ["SpeakerKeep"])
    ],
    targets: [
        .target(
            name: "SpeakerKeepCore",
            path: "Sources/SpeakerKeepCore",
            linkerSettings: [
                .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("AVFAudio"),
                .linkedFramework("ServiceManagement")
            ]
        ),
        .executableTarget(
            name: "SpeakerKeep",
            dependencies: ["SpeakerKeepCore"],
            path: "Sources/SpeakerKeep"
        ),
        .testTarget(
            name: "SpeakerKeepTests",
            dependencies: ["SpeakerKeepCore"],
            path: "Tests/SpeakerKeepTests"
        )
    ]
)
