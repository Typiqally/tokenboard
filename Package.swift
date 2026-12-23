// swift-tools-version: 6.0
import PackageDescription

// The app is AppKit and SwiftUI, so it exists only on macOS. Linux replaces two things macOS provides: CryptoKit, with
// Apple's swift-crypto, and a few calls glibc hides from Swift, with a C shim. macOS builds have no dependencies.
#if os(Linux)
let dependencies: [Package.Dependency] = [
    .package(url: "https://github.com/apple/swift-crypto.git", exact: "5.4.0")
]
let platformCoreDependencies: [Target.Dependency] = [
    "CLinuxSupport",
    .product(name: "Crypto", package: "swift-crypto")
]
let platformProducts: [Product] = [
    .executable(name: "tokenboard", targets: ["TokenboardCLI"])
]
let platformTargets: [Target] = [
    .target(name: "CLinuxSupport"),
    .executableTarget(name: "TokenboardCLI", dependencies: ["TokenboardCore"]),
    .testTarget(name: "TokenboardCLITests", dependencies: ["TokenboardCLI", "TokenboardCore"])
]
#else
let dependencies: [Package.Dependency] = []
let platformCoreDependencies: [Target.Dependency] = []
let platformProducts: [Product] = [
    .executable(name: "TokenboardApp", targets: ["TokenboardApp"])
]
let platformTargets: [Target] = [
    .executableTarget(name: "TokenboardApp", dependencies: ["TokenboardCore"]),
    .testTarget(name: "TokenboardAppTests", dependencies: ["TokenboardApp", "TokenboardCore"])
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
        .systemLibrary(name: "CSQLite", providers: [.apt(["libsqlite3-dev"])]),
        .target(name: "TokenboardCore", dependencies: ["CSQLite"] + platformCoreDependencies),
        .testTarget(name: "TokenboardCoreTests", dependencies: ["TokenboardCore"])
    ] + platformTargets
)
