import CGtk

/// A D-Bus value.
///
/// Swift may release an object right after its last use, which for `value.pointer` is before the C call that takes the
/// pointer. So the pointer is lent for the length of a closure and never handed out.
package final class Variant {
    private let pointer: OpaquePointer

    /// Takes ownership of a floating reference, or adds one to an owned value.
    package init(_ pointer: OpaquePointer) {
        self.pointer = g_variant_ref_sink(pointer)
    }

    /// Takes over a reference the caller owns.
    package init(owned pointer: OpaquePointer) {
        self.pointer = pointer
    }

    deinit { g_variant_unref(pointer) }

    package func withPointer<Result>(_ body: (OpaquePointer) throws -> Result) rethrows -> Result {
        try withExtendedLifetime(self) { try body(pointer) }
    }

    /// Another reference, for a caller that takes one over.
    package func retainedPointer() -> OpaquePointer { withPointer { g_variant_ref($0) } }

    private static func withPointers<Result>(
        _ values: [Variant],
        _ body: (inout [OpaquePointer?]) -> Result
    ) -> Result {
        withExtendedLifetime(values) {
            var pointers = values.map { Optional($0.pointer) }
            return body(&pointers)
        }
    }

    // MARK: Making

    package static func string(_ value: String) -> Variant { Variant(g_variant_new_string(value)) }
    package static func objectPath(_ value: String) -> Variant { Variant(g_variant_new_object_path(value)) }
    package static func bool(_ value: Bool) -> Variant { Variant(g_variant_new_boolean(value ? 1 : 0)) }
    package static func int32(_ value: Int32) -> Variant { Variant(g_variant_new_int32(value)) }
    package static func uint32(_ value: UInt32) -> Variant { Variant(g_variant_new_uint32(value)) }
    package static func boxed(_ value: Variant) -> Variant { value.withPointer { Variant(g_variant_new_variant($0)) } }

    package static func tuple(_ values: [Variant]) -> Variant {
        withPointers(values) { Variant(g_variant_new_tuple(&$0, gsize($0.count))) }
    }

    /// - Parameter type: the elements' type, which an empty array cannot tell.
    package static func array(of type: String, _ values: [Variant]) -> Variant {
        let elementType = g_variant_type_new(type)
        defer { g_variant_type_free(elementType) }
        return withPointers(values) { Variant(g_variant_new_array(elementType, &$0, gsize($0.count))) }
    }

    package static func strings(_ values: [String]) -> Variant { array(of: "s", values.map(string)) }

    /// `a{sv}`, in the order of the names, so equal properties make equal messages.
    package static func properties(_ values: [String: Variant]) -> Variant {
        array(of: "{sv}", values.sorted { $0.key < $1.key }.map { name, value in
            string(name).withPointer { name in
                boxed(value).withPointer { Variant(g_variant_new_dict_entry(name, $0)) }
            }
        })
    }

    // MARK: Reading

    package var type: String { withPointer { String(cString: g_variant_get_type_string($0)) } }
    package var count: Int { isContainer ? withPointer { Int(g_variant_n_children($0)) } : 0 }

    package var string: String? {
        guard ["s", "o", "g"].contains(type) else { return nil }
        return withPointer { String(cString: g_variant_get_string($0, nil)) }
    }

    package var bool: Bool? { type == "b" ? withPointer { g_variant_get_boolean($0) != 0 } : nil }
    package var int32: Int32? { type == "i" ? withPointer { g_variant_get_int32($0) } : nil }
    package var uint32: UInt32? { type == "u" ? withPointer { g_variant_get_uint32($0) } : nil }

    /// What a `v` holds, however deep; anything else is itself.
    package var unboxed: Variant {
        guard type == "v" else { return self }
        return withPointer { Variant(owned: g_variant_get_variant($0)) }.unboxed
    }

    package subscript(index: Int) -> Variant? {
        guard index >= 0, index < count else { return nil }
        return withPointer { Variant(owned: g_variant_get_child_value($0, gsize(index))) }
    }

    package var children: [Variant] { (0..<count).compactMap { self[$0] } }

    /// The value under `name` in an `a{sv}`.
    package subscript(name: String) -> Variant? {
        guard type == "a{sv}" else { return nil }
        return children.first { $0[0]?.string == name }?[1]?.unboxed
    }

    private var isContainer: Bool { withPointer { g_variant_is_container($0) != 0 } }
}
