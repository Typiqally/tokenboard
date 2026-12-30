// swift-tools-version: 6.0
import PackageDescription

// TokenboardCore reads and counts; TokenboardAppLogic is everything an app does with that short of drawing it. Both
// build on macOS and Linux. Each system has its own app on top: AppKit and SwiftUI on macOS, GTK 4 on Linux, where
// TokenboardLinuxSystem holds what needs no window, such as the tray icon. Linux replaces two things macOS provides:
// CryptoKit, with Apple's swift-crypto, and a few calls glibc hides from Swift, with a C shim. macOS builds have no
// dependencies.
#if os(Linux)
let dependencies: [Package.Dependency] = [
    .package(url: "https://github.com/apple/swift-crypto.git", exact: "5.4.0")
]
let platformCoreDependencies: [Target.Dependency] = [
    "CLinuxSupport",
    .product(name: "Crypto", package: "swift-crypto")
]
let platformAppLogicDependencies: [Target.Dependency] = ["CLinuxSupport"]
let platformProducts: [Product] = [
    .executable(name: "tokenboard", targets: ["TokenboardCLI"]),
    .executable(name: "tokenboard-app", targets: ["TokenboardLinux"])
]
let platformTargets: [Target] = [
    .target(name: "CLinuxSupport"),
    .executableTarget(name: "TokenboardCLI", dependencies: ["TokenboardCore"]),
    .testTarget(name: "TokenboardCLITests", dependencies: ["TokenboardCLI", "TokenboardCore"]),
    .systemLibrary(name: "CGtk", pkgConfig: "gtk4", providers: [.apt(["libgtk-4-dev"])]),
    // Uses GTK's headers, so it needs the flags that come with CGtk.
    .target(name: "CX11Window", dependencies: ["CGtk"], linkerSettings: [.linkedLibrary("X11")]),
    .target(name: "TokenboardLinuxSystem", dependencies: ["CGtk", "TokenboardAppLogic", "TokenboardCore"]),
    .executableTarget(
        name: "TokenboardLinux",
        dependencies: ["CGtk", "CX11Window", "TokenboardLinuxSystem", "TokenboardAppLogic", "TokenboardCore"]
    ),
    .testTarget(
        name: "TokenboardLinuxTests",
        dependencies: [
            "TokenboardLinux", "TokenboardLinuxSystem", "TokenboardAppLogic", "TokenboardAppLogicTestSupport",
            "TokenboardCore"
        ]
    )
]
#else
let dependencies: [Package.Dependency] = []
let platformCoreDependencies: [Target.Dependency] = []
let platformAppLogicDependencies: [Target.Dependency] = []
let platformProducts: [Product] = [
    .executable(name: "TokenboardApp", targets: ["TokenboardApp"])
]
let platformTargets: [Target] = [
    .executableTarget(name: "TokenboardApp", dependencies: ["TokenboardAppLogic", "TokenboardCore"]),
    .testTarget(
        name: "TokenboardAppTests",
        dependencies: ["TokenboardApp", "TokenboardAppLogic", "TokenboardAppLogicTestSupport", "TokenboardCore"]
    )
]
#endif

// CI splits the Mac tests over two machines and builds on each only the half it runs: "core" leaves out everything of
// the app, and "app" leaves out the core's tests. Without the variable there is only the whole package.
let testPart = Context.environment["TOKENBOARD_TEST_PART"]
func isInTestPart(_ target: Target) -> Bool {
    switch testPart {
    case "core": !target.name.hasPrefix("TokenboardApp")
    case "app": target.name != "TokenboardCoreTests"
    default: true
    }
}

let package = Package(
    name: "Tokenboard",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "TokenboardCore", targets: ["TokenboardCore"])
    ] + (testPart == "core" ? [] : platformProducts),
    dependencies: dependencies,
    targets: ([
        .systemLibrary(name: "CSQLite", providers: [.apt(["libsqlite3-dev"])]),
        .target(name: "TokenboardCore", dependencies: ["CSQLite"] + platformCoreDependencies),
        .testTarget(name: "TokenboardCoreTests", dependencies: ["TokenboardCore"]),
        .target(name: "TokenboardAppLogic", dependencies: ["TokenboardCore"] + platformAppLogicDependencies),
        // Fixtures that the tests on every system and the Mac app's tests share.
        .target(
            name: "TokenboardAppLogicTestSupport",
            dependencies: ["TokenboardAppLogic", "TokenboardCore"],
            path: "Tests/TokenboardAppLogicTestSupport"
        ),
        .testTarget(
            name: "TokenboardAppLogicTests",
            dependencies: ["TokenboardAppLogic", "TokenboardAppLogicTestSupport", "TokenboardCore"]
        )
    ] + platformTargets).filter(isInTestPart)
)
