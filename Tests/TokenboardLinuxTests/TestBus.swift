import CGtk
import Foundation
import TokenboardLinuxSystem
import XCTest

/// A message bus of the test's own, so nothing touches the desktop's.
@MainActor
final class TestBus {
    private let bus: OpaquePointer
    let address: String

    init() {
        bus = g_test_dbus_new(G_TEST_DBUS_NONE)
        Self.keepingTheDisplay { [bus] in g_test_dbus_up(bus) }
        address = String(cString: g_test_dbus_get_bus_address(bus))
    }

    func connect() throws -> DBusConnection { try DBusConnection(address: address) }

    func stop() {
        Self.keepingTheDisplay {
            g_test_dbus_stop(bus)
            g_object_unref(gpointer(bus))
        }
    }

    /// GLib takes the display away from the whole process when such a bus starts and when it is freed; the window's
    /// tests, which run later, need theirs.
    private static func keepingTheDisplay(_ body: () -> Void) {
        let displays = ProcessInfo.processInfo.environment.filter { ["DISPLAY", "WAYLAND_DISPLAY"].contains($0.key) }
        body()
        for (name, value) in displays { setenv(name, value, 1) }
    }
}

/// Lets GLib deliver, as its main loop does in the app, until `condition` holds.
@MainActor
func eventually(
    _ what: String,
    file: StaticString = #filePath,
    line: UInt = #line,
    until condition: @MainActor () -> Bool
) async {
    let deadline = ContinuousClock.now.advanced(by: .seconds(10))
    while ContinuousClock.now < deadline {
        while g_main_context_iteration(nil, 0) != 0 {}
        if condition() { return }
        try? await Task.sleep(for: .milliseconds(1))
    }
    XCTFail("timed out waiting for \(what)", file: file, line: line)
}

/// Lets GLib deliver for a while, to see that nothing more comes.
@MainActor
func pump(milliseconds: Int) async {
    let end = ContinuousClock.now.advanced(by: .milliseconds(milliseconds))
    while ContinuousClock.now < end {
        while g_main_context_iteration(nil, 0) != 0 {}
        try? await Task.sleep(for: .milliseconds(1))
    }
}

/// Runs `body`, which waits for the bus, while GLib delivers.
@MainActor
func pumping<Value>(_ body: @escaping @MainActor () async throws -> Value) async throws -> Value {
    var result: Result<Value, any Error>?
    Task { @MainActor in
        do { result = .success(try await body()) } catch { result = .failure(error) }
    }
    await eventually("an answer") { result != nil }
    return try XCTUnwrap(result).get()
}

/// A stand-in for something the desktop runs, which records what it is asked.
@MainActor
final class FakeService: DBusConnection.Object {
    static let interface = ""
    private(set) var calls: [(method: String, arguments: Variant)] = []
    var answers: [String: Variant] = [:]
    /// How many calls get an error before the answers start.
    var refusals = 0
    var properties: [String: Variant] = [:]

    func call(_ method: String, _ arguments: Variant) -> Variant? {
        calls.append((method, arguments))
        if refusals > 0 {
            refusals -= 1
            return nil
        }
        return answers[method] ?? .tuple([])
    }

    func property(_ name: String) -> Variant? { properties[name] }
}
