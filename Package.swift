// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "SingLite",
    platforms: [
        .macOS(.v26)
    ],
    products: [
        .executable(name: "SingLite", targets: ["SingLite"])
    ],
    targets: [
        .target(
            name: "SingLiteCore",
            path: "Sources/SingLiteCore"
        ),
        .executableTarget(
            name: "SingLite",
            dependencies: ["SingLiteCore"],
            path: "Sources/SingLite",
            swiftSettings: [
                .defaultIsolation(MainActor.self)
            ],
            linkerSettings: [
                .linkedFramework("AVFoundation"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("AppKit")
            ]
        ),
        .testTarget(
            name: "SingLiteCoreTests",
            dependencies: ["SingLiteCore"],
            path: "Tests/SingLiteCoreTests"
        )
    ]
)
