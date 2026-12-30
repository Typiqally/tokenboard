// swift-tools-version: 6.0
import PackageDescription

// TokenboardCore reads and counts; TokenboardAppLogic is everything an app does with that short of drawing it. Both
// build on macOS, Linux and Windows. The app itself is AppKit and SwiftUI, so it exists only on macOS. macOS builds
// have no dependencies. Linux replaces two things macOS provides: CryptoKit, with Apple's swift-crypto, and a few calls
// glibc hides from Swift, with a C shim. Windows has its own hashing and brings its file, pipe and process calls in a C
// target of ours; only SQLite is missing there, so it is built from the copy the Swift project itself uses.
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
    .executable(name: "tokenboard", targets: ["TokenboardCLI"])
]
let sqlite = Target.systemLibrary(name: "CSQLite", providers: [.apt(["libsqlite3-dev"])])
let platformTargets: [Target] = [
    .target(name: "CLinuxSupport"),
    .executableTarget(name: "TokenboardCLI", dependencies: ["TokenboardCore"]),
    .testTarget(name: "TokenboardCLITests", dependencies: ["TokenboardCLI", "TokenboardCore"])
]
#elseif os(Windows)
let dependencies: [Package.Dependency] = [
    .package(url: "https://github.com/swiftlang/swift-toolchain-sqlite.git", exact: "1.0.13")
]
let platformCoreDependencies: [Target.Dependency] = ["CWindowsSupport"]
let platformAppLogicDependencies: [Target.Dependency] = ["CWindowsSupport"]
let platformProducts: [Product] = [
    .executable(name: "tokenboard", targets: ["TokenboardCLI"])
]
let sqlite = Target.target(
    name: "CSQLite",
    dependencies: [.product(name: "SwiftToolchainCSQLite", package: "swift-toolchain-sqlite")],
    path: "Sources/CSQLiteWindows"
)
let platformTargets: [Target] = [
    .target(
        name: "CWindowsSupport",
        linkerSettings: ["advapi32", "bcrypt", "ntdll", "ole32", "shell32"].map { .linkedLibrary($0) }
    ),
    .executableTarget(name: "TokenboardCLI", dependencies: ["TokenboardCore"]),
    .testTarget(name: "TokenboardCLITests", dependencies: ["TokenboardCLI", "TokenboardCore"])
]
#else
let dependencies: [Package.Dependency] = []
let platformCoreDependencies: [Target.Dependency] = []
let platformAppLogicDependencies: [Target.Dependency] = []
let platformProducts: [Product] = [
    .executable(name: "TokenboardApp", targets: ["TokenboardApp"])
]
let sqlite = Target.systemLibrary(name: "CSQLite")
let platformTargets: [Target] = [
    .executableTarget(name: "TokenboardApp", dependencies: ["TokenboardAppLogic", "TokenboardCore"]),
    .testTarget(
        name: "TokenboardAppTests",
        dependencies: ["TokenboardApp", "TokenboardAppLogic", "TokenboardAppLogicTestSupport", "TokenboardCore"]
    )
]
#endif

let package = Package(
    name: "Tokenboard",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "TokenboardCore", targets: ["TokenboardCore"])
    ] + platformProducts,
    dependencies: dependencies,
    targets: [
        sqlite,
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
    ] + platformTargets
)
