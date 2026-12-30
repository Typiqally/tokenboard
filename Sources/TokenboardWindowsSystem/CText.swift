import Foundation

extension String {
    /// For a C function that takes several texts at once. The caller deallocates it.
    package func copiedForC() -> UnsafeMutablePointer<CChar> {
        let text = utf8CString
        let copy = UnsafeMutablePointer<CChar>.allocate(capacity: text.count)
        text.withUnsafeBufferPointer { copy.initialize(from: $0.baseAddress!, count: text.count) }
        return copy
    }
}

extension URL {
    /// The file's path as Windows' own programs write it: `C:\Users\Ada\file.txt`.
    package var nativePath: String { path.replacing("/", with: "\\") }
}
