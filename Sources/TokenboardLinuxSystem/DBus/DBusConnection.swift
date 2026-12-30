import CGtk
import Foundation
import TokenboardCore

package struct DBusFailure: Error, Equatable, CustomStringConvertible {
    package let description: String
}

/// One connection to a message bus. Everything on it happens on the main actor, where GLib's loop delivers it.
@MainActor
package final class DBusConnection {
    package enum Bus { case session, system }

    /// Answers the calls and property reads of one interface.
    @MainActor
    package protocol Object: AnyObject, Sendable {
        /// The interface's description, as the bus's own tools print it.
        static var interface: String { get }
        /// `nil` for a method the object does not know.
        func call(_ method: String, _ arguments: Variant) -> Variant?
        func property(_ name: String) -> Variant?
    }

    private static let logger = CoreLogger(subsystem: BuildInfo.bundleIdentifier, category: "dbus")
    /// How long a call may take before it counts as failed.
    private static let timeoutMilliseconds: gint = 10_000

    private let connection: OpaquePointer
    private var subscriptions: [guint] = []

    /// `nil` without such a bus, as in a session without a desktop.
    package init?(_ bus: Bus) {
        var error: UnsafeMutablePointer<GError>?
        guard let connection = g_bus_get_sync(bus == .session ? G_BUS_TYPE_SESSION : G_BUS_TYPE_SYSTEM, nil, &error) else {
            Self.logger.notice("No \(bus == .session ? "session" : "system", privacy: .public) bus: \(Self.take(&error), privacy: .public)")
            return nil
        }
        self.connection = connection
        // By default GLib ends the program when the bus goes away.
        g_dbus_connection_set_exit_on_close(connection, 0)
    }

    /// Another connection to the bus at `address`, beside the one the app shares.
    package init(address: String) throws(DBusFailure) {
        var error: UnsafeMutablePointer<GError>?
        let flags = GDBusConnectionFlags(
            G_DBUS_CONNECTION_FLAGS_AUTHENTICATION_CLIENT.rawValue
                | G_DBUS_CONNECTION_FLAGS_MESSAGE_BUS_CONNECTION.rawValue
        )
        guard let connection = g_dbus_connection_new_for_address_sync(address, flags, nil, nil, &error) else {
            throw DBusFailure(description: Self.take(&error))
        }
        self.connection = connection
    }

    package var uniqueName: String { g_dbus_connection_get_unique_name(connection).map { String(cString: $0) } ?? "" }

    // MARK: Calling

    package func call(
        _ destination: String,
        _ path: String,
        _ interface: String,
        _ method: String,
        _ arguments: Variant = .tuple([])
    ) async throws(DBusFailure) -> Variant {
        let result: Result<Reply, DBusFailure> = await withCheckedContinuation { continuation in
            let pending = PendingCall { continuation.resume(returning: $0) }
            arguments.withPointer { message in
                g_dbus_connection_call(
                    connection, destination, path, interface, method, message, nil,
                    G_DBUS_CALL_FLAGS_NONE, Self.timeoutMilliseconds, nil, { source, result, data in
                        var error: UnsafeMutablePointer<GError>?
                        let reply = g_dbus_connection_call_finish(OpaquePointer(source), result, &error)
                        let pending = Unmanaged<PendingCall>.fromOpaque(data!).takeRetainedValue()
                        if let reply {
                            pending.finish(.success(Reply(Variant(owned: reply))))
                        } else {
                            pending.finish(.failure(DBusFailure(description: DBusConnection.take(&error))))
                        }
                    }, Unmanaged.passRetained(pending).toOpaque()
                )
            }
        }
        return try result.get().value
    }

    package func property(_ destination: String, _ path: String, _ interface: String, _ name: String) async -> Variant? {
        let arguments = Variant.tuple([.string(interface), .string(name)])
        let reply = try? await call(destination, path, "org.freedesktop.DBus.Properties", "Get", arguments)
        return reply?[0]?.unboxed
    }

    // MARK: Listening

    package func subscribe(
        to signal: String,
        interface: String,
        path: String? = nil,
        from sender: String? = nil,
        _ handler: @escaping @MainActor (Variant) -> Void
    ) {
        subscriptions.append(g_dbus_connection_signal_subscribe(
            connection, sender, interface, signal, path, nil, G_DBUS_SIGNAL_FLAGS_NONE, { _, _, _, _, _, arguments, data in
                guard let arguments, let data else { return }
                let received = Reply(Variant(arguments))
                let handler = Unmanaged<SignalHandler>.fromOpaque(data).takeUnretainedValue()
                MainActor.assumeIsolated { handler.body(received.value) }
            }, Unmanaged.passRetained(SignalHandler(handler)).toOpaque(), { data in
                Unmanaged<SignalHandler>.fromOpaque(data!).release()
            }
        ))
    }

    /// Runs `onChange` with whether `name` has an owner: now, and whenever that changes.
    package func watch(_ name: String, onChange: @escaping @MainActor (Bool) -> Void) {
        let handler = SignalHandler { onChange($0[0]?.bool == true) }
        g_bus_watch_name_on_connection(
            connection, name, G_BUS_NAME_WATCHER_FLAGS_NONE,
            { _, _, _, data in DBusConnection.report(true, data) },
            { _, _, data in DBusConnection.report(false, data) },
            Unmanaged.passRetained(handler).toOpaque(),
            { Unmanaged<SignalHandler>.fromOpaque($0!).release() }
        )
    }

    nonisolated private static func report(_ isOwned: Bool, _ data: gpointer?) {
        guard let data else { return }
        let handler = Unmanaged<SignalHandler>.fromOpaque(data).takeUnretainedValue()
        MainActor.assumeIsolated { handler.body(.tuple([.bool(isOwned)])) }
    }

    // MARK: Offering

    package func own(_ name: String) {
        g_bus_own_name_on_connection(connection, name, G_BUS_NAME_OWNER_FLAGS_NONE, nil, nil, nil, nil)
    }

    /// Offers `object` at `path` for as long as the connection lives.
    package func register(_ object: any Object, at path: String, interface xml: String? = nil) throws(DBusFailure) {
        var error: UnsafeMutablePointer<GError>?
        guard let node = g_dbus_node_info_new_for_xml(xml ?? type(of: object).interface, &error) else {
            throw DBusFailure(description: Self.take(&error))
        }
        defer { g_dbus_node_info_unref(node) }
        var table = GDBusInterfaceVTable()
        table.method_call = { _, _, _, _, method, arguments, invocation, data in
            guard let method, let arguments, let invocation, let data else { return }
            let name = String(cString: method)
            let received = Reply(Variant(arguments))
            let box = Unmanaged<ObjectBox>.fromOpaque(data).takeUnretainedValue()
            let answer = MainActor.assumeIsolated { box.object.call(name, received.value).map(Reply.init) }
            if let answer {
                answer.value.withPointer { g_dbus_method_invocation_return_value(invocation, $0) }
            } else {
                g_dbus_method_invocation_return_dbus_error(
                    invocation, "org.freedesktop.DBus.Error.UnknownMethod", "Unknown method \(name)"
                )
            }
        }
        table.get_property = { _, _, _, _, property, error, data in
            guard let property, let data else { return nil }
            let name = String(cString: property)
            let box = Unmanaged<ObjectBox>.fromOpaque(data).takeUnretainedValue()
            guard let value = MainActor.assumeIsolated({ box.object.property(name).map(Reply.init) }) else {
                g_set_error_literal(error, g_dbus_error_quark(), Int32(G_DBUS_ERROR_UNKNOWN_PROPERTY.rawValue), name)
                return nil
            }
            // The caller takes over one reference.
            return value.value.retainedPointer()
        }
        let box = Unmanaged.passRetained(ObjectBox(object))
        let identifier = g_dbus_connection_register_object(
            connection, path, node.pointee.interfaces[0], &table, box.toOpaque(),
            { Unmanaged<ObjectBox>.fromOpaque($0!).release() }, &error
        )
        guard identifier != 0 else { throw DBusFailure(description: Self.take(&error)) }
    }

    package func emit(_ signal: String, interface: String, path: String, _ arguments: Variant = .tuple([])) {
        _ = arguments.withPointer { g_dbus_connection_emit_signal(connection, nil, path, interface, signal, $0, nil) }
    }

    /// The error's words; frees it.
    nonisolated private static func take(_ error: inout UnsafeMutablePointer<GError>?) -> String {
        defer { g_clear_error(&error) }
        return error.map { String(cString: $0.pointee.message) } ?? "unknown error"
    }
}

/// A value on its way between GLib's callback and the main actor, which are the same thread.
private struct Reply: @unchecked Sendable {
    let value: Variant

    init(_ value: Variant) {
        self.value = value
    }
}

private final class PendingCall {
    let finish: (Result<Reply, DBusFailure>) -> Void

    init(_ finish: @escaping (Result<Reply, DBusFailure>) -> Void) {
        self.finish = finish
    }
}

private final class SignalHandler: Sendable {
    let body: @MainActor (Variant) -> Void

    init(_ body: @escaping @MainActor (Variant) -> Void) {
        self.body = body
    }
}

private final class ObjectBox: Sendable {
    let object: any DBusConnection.Object

    init(_ object: any DBusConnection.Object) {
        self.object = object
    }
}
