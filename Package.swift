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
            name: "CRubberBand",
            path: "Sources/CRubberBand",
            exclude: [
                "vendor"
            ],
            publicHeadersPath: "include",
            cxxSettings: [
                .headerSearchPath("vendor"),
                .headerSearchPath("vendor/rubberband"),
                .headerSearchPath("vendor/src"),
                .unsafeFlags(["-O3", "-DNDEBUG"])
            ],
            linkerSettings: [
                .linkedFramework("Accelerate")
            ]
        ),
        .target(
            name: "SingLiteCore",
            dependencies: ["CRubberBand"],
            path: "Sources/SingLiteCore",
            linkerSettings: [
                .linkedFramework("Accelerate")
            ]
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
    ],
    cxxLanguageStandard: .cxx17
)
