// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "QikCalCore",
    platforms: [.iOS("26.0")],
    products: [
        .library(name: "QikCalCore", targets: ["QikCalCore"]),
    ],
    targets: [
        .target(name: "QikCalCore")
    ]
)
