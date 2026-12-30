import Foundation
@testable import TokenboardCore

/// Programs every system has, doing what the tests of child processes need.
enum TestProgram {
    #if os(Windows)
    private static let system = URL(fileURLWithPath: "C:/Windows/System32", isDirectory: true)
    /// Without it Windows' own networking does not start, not even for `ping`.
    static let environment = ["SystemRoot": "C:\\Windows"]
    private static let ping = "ping -n 31 127.0.0.1"

    static func shell(_ command: String) -> (URL, [String]) {
        (system.appending(path: "cmd.exe"), ["/d", "/c", command])
    }

    /// `timeout` refuses to run without a console, so it pings itself once a second.
    static let runsFor30Seconds = (system.appending(path: "PING.EXE"), ["-n", "31", "127.0.0.1"])
    static let printsWithoutEnd = shell("for /l %i in (0,0,1) do @echo y")
    static let printsItsEnvironment = shell("set")
    static let printsDoneAndLeavesAChild = shell("echo done& start /b \(ping)")
    static let startsAChildAndWaits = shell("start /b \(ping) & \(ping)")
    #else
    static let environment: [String: String] = [:]

    static func shell(_ command: String) -> (URL, [String]) {
        (URL(fileURLWithPath: "/bin/sh"), ["-c", command])
    }

    static let runsFor30Seconds = (URL(fileURLWithPath: "/bin/sleep"), ["30"])
    static let printsWithoutEnd = (URL(fileURLWithPath: "/usr/bin/yes"), [String]())
    static let printsItsEnvironment = (URL(fileURLWithPath: "/usr/bin/env"), [String]())
    static let printsDoneAndLeavesAChild = shell("echo done; sleep 30 & exit 0")
    static let startsAChildAndWaits = shell("sleep 30 & sleep 30")
    #endif
}

extension ProcessRequest {
    init(_ program: (URL, [String]), timeout: TimeInterval, maximumOutputBytes: Int = 1_024) {
        self.init(
            executable: program.0, arguments: program.1, environment: TestProgram.environment,
            timeout: timeout, maximumOutputBytes: maximumOutputBytes
        )
    }
}
