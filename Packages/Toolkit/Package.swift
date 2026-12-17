// swift-tools-version: 6.2
import PackageDescription

let modules: [(name: String, extra: [Target.Dependency])] = [
    ("Clipboard", []),
    ("DevText", [.product(name: "Yams", package: "Yams")]),
    ("Encoders", []),
    ("Everyday", []),
    ("Images", [.product(name: "libwebp", package: "libwebp-Xcode")]),
    ("PDFs", []),
    ("Media", [.product(name: "LAME", package: "LAME")]),
]

let package = Package(
    name: "Toolkit",
    platforms: [.macOS(.v26)],
    products: [.library(name: "Core", targets: ["Core"])]
        + modules.map { .library(name: $0.name, targets: [$0.name]) },
    dependencies: [
        .package(url: "https://github.com/jpsim/Yams.git", exact: "6.3.0"),
        .package(url: "https://github.com/SDWebImage/libwebp-Xcode.git", exact: "1.6.0"),
        .package(path: "../LAME"),
    ],
    targets: [
        .target(name: "Core"),
        .testTarget(name: "CoreTests", dependencies: ["Core"]),
    ]
        + modules.map { .target(name: $0.name, dependencies: ["Core"] + $0.extra) }
        + modules.map { .testTarget(name: "\($0.name)Tests", dependencies: ["Core", .target(name: $0.name)] + $0.extra) }
)
