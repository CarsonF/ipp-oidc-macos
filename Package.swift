// swift-tools-version: 5.10

import PackageDescription

var packageDependencies: [Package.Dependency] = []
var packageProducts: [Product] = [
    .library(name: "IppOidcCore", targets: ["IppOidcCore"]),
]
var packageTargets: [Target] = [
    .target(
        name: "IppOidcCore",
        path: "Sources/IppOidcCore"
    ),
    .testTarget(
        name: "IppOidcCoreTests",
        dependencies: ["IppOidcCore"],
        path: "Tests/IppOidcCoreTests"
    ),
]

#if os(macOS)
packageDependencies.append(
    .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.6.0")
)
packageProducts.append(
    .executable(name: "IppOidcApp", targets: ["IppOidcApp"])
)
packageTargets.append(
    .executableTarget(
        name: "IppOidcApp",
        dependencies: [
            "IppOidcCore",
            .product(name: "Sparkle", package: "Sparkle"),
        ],
        path: "Sources/IppOidcApp",
        linkerSettings: [
            .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"]),
        ]
    )
)
#endif

let package = Package(
    name: "IppOidcMacOS",
    platforms: [
        .macOS(.v14),
    ],
    products: packageProducts,
    dependencies: packageDependencies,
    targets: packageTargets
)
