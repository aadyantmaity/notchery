// swift-tools-version: 6.2
import PackageDescription

let modules = [
    "Core", "Clipboard", "DevText", "Encoders", "Everyday", "Images", "PDFs", "Media",
]

let package = Package(
    name: "Notchery",
    platforms: [.macOS(.v26)],
    dependencies: [.package(path: "../Packages/Toolkit")],
    targets: [
        .executableTarget(
            name: "Notchery",
            dependencies: modules.map { .product(name: $0, package: "Toolkit") },
            linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]
        ),
        .testTarget(name: "NotcheryTests", dependencies: ["Notchery"]),
    ]
)
