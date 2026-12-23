// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "LassoText",
    platforms: [.macOS(.v15)],
    products: [.executable(name: "LassoText", targets: ["LassoText"])],
    dependencies: [.package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.8.1")],
    targets: [
        .target(name: "LassoCore"),
        .target(name: "LassoCapture", dependencies: ["LassoCore"]),
        .target(name: "LassoIssueReporting"),
        .target(name: "LassoMenuBar"),
        .target(name: "LassoUpdates", dependencies: [.product(name: "Sparkle", package: "Sparkle")]),
        .executableTarget(
            name: "LassoText",
            dependencies: ["LassoCore", "LassoCapture", "LassoIssueReporting", "LassoMenuBar", "LassoUpdates"],
            // The packaged app loads Sparkle from its own Frameworks folder.
            linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]
        ),
        .testTarget(name: "LassoCaptureTests", dependencies: ["LassoCapture"]),
        .testTarget(name: "LassoCoreTests", dependencies: ["LassoCore"]),
        .testTarget(name: "LassoIssueReportingTests", dependencies: ["LassoIssueReporting"]),
        .testTarget(name: "LassoMenuBarTests", dependencies: ["LassoMenuBar"]),
        .testTarget(name: "LassoUpdatesTests", dependencies: ["LassoUpdates"]),
    ]
)
