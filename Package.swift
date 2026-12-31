// swift-tools-version: 6.0
import PackageDescription

// TokenboardCore reads and counts; TokenboardAppLogic is everything an app does with that short of drawing it. Both
// build on macOS, Linux and Windows. Each system has its own app on top: AppKit and SwiftUI on macOS, GTK 4 on Linux, and
// Win32 with Direct2D on Windows, whose calls are in the C++ target CWindowsUI. TokenboardLinuxSystem and
// TokenboardWindowsSystem hold what needs no window, such as starting at login. macOS builds have no dependencies. Linux replaces two things macOS provides: CryptoKit, with Apple's swift-crypto, and a few calls glibc
// hides from Swift, with a C shim. Windows has its own hashing and brings its file, pipe and process calls in a C target
// of ours. Its SQLite differs with the version of Windows, so ours is built from the copy the Swift project itself uses.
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
let sqlite = Target.systemLibrary(name: "CSQLite", providers: [.apt(["libsqlite3-dev"])])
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
        dependencies: ["CGtk", "CX11Window", "TokenboardLinuxSystem", "TokenboardAppLogic", "TokenboardCore"],
        // Comes with GTK, which finds its fonts through it.
        linkerSettings: [.linkedLibrary("fontconfig")]
    ),
    .testTarget(
        name: "TokenboardLinuxTests",
        dependencies: [
            "TokenboardLinux", "TokenboardLinuxSystem", "TokenboardAppLogic", "TokenboardAppLogicTestSupport",
            "TokenboardCore"
        ]
    )
]
#elseif os(Windows)
let dependencies: [Package.Dependency] = [
    .package(url: "https://github.com/swiftlang/swift-toolchain-sqlite.git", exact: "1.0.13")
]
let platformCoreDependencies: [Target.Dependency] = ["CWindowsSupport"]
let platformAppLogicDependencies: [Target.Dependency] = ["CWindowsSupport"]
let platformProducts: [Product] = [
    .executable(name: "tokenboard", targets: ["TokenboardCLI"]),
    .executable(name: "tokenboard-app", targets: ["TokenboardWindows"])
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
    .testTarget(name: "TokenboardCLITests", dependencies: ["TokenboardCLI", "TokenboardCore"]),
    .target(
        name: "CWindowsUI",
        // Visual Studio's C++ library asks for a newer Clang than Swift has, although what is used here works with it.
        cxxSettings: [.define("_ALLOW_COMPILER_AND_STL_VERSION_MISMATCH")],
        linkerSettings: [
            "advapi32", "comctl32", "d2d1", "dwmapi", "dwrite", "gdi32", "ole32", "oleaut32", "runtimeobject", "shcore",
            "shell32", "uiautomationcore", "user32", "uxtheme", "windowscodecs", "wtsapi32"
        ].map { .linkedLibrary($0) }
    ),
    .target(
        name: "TokenboardWindowsSystem",
        dependencies: ["CWindowsUI", "CWindowsSupport", "TokenboardAppLogic", "TokenboardCore"]
    ),
    .executableTarget(
        name: "TokenboardWindows",
        dependencies: ["CWindowsUI", "TokenboardWindowsSystem", "TokenboardAppLogic", "TokenboardCore"]
    ),
    .testTarget(
        name: "TokenboardWindowsTests",
        dependencies: [
            "CWindowsUI", "TokenboardWindows", "TokenboardWindowsSystem", "TokenboardAppLogic",
            "TokenboardAppLogicTestSupport", "TokenboardCore"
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
let sqlite = Target.systemLibrary(name: "CSQLite")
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
    ] + platformTargets).filter(isInTestPart),
    cxxLanguageStandard: .cxx17
)
