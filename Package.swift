// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "iView",
    platforms: [.macOS("26.0")],
    targets: [
        .executableTarget(
            name: "iView",
            path: "Sources/iView",
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("Carbon"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("Speech"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("AVFAudio"),
                .linkedFramework("PDFKit"),
                .linkedFramework("Network"),
            ]
        ),
        .testTarget(
            name: "iViewTests",
            dependencies: ["iView"],
            path: "Tests/iViewTests",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
