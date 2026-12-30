#if os(Windows)
import CWindowsSupport
import Foundation
import TokenboardAppLogic

extension CurlChecks {
    /// With the curl that comes with Windows, found by asking Windows rather than the environment.
    package static var system: CurlChecks? {
        var buffer = [wchar_t](repeating: 0, count: 1_024)
        let length = Int(tokenboard_known_folder(tokenboard_folder_windows, &buffer, UInt32(buffer.count)))
        guard length > 0, length < buffer.count else { return nil }
        let windows = URL(fileURLWithPath: String(decoding: buffer[..<length], as: UTF16.self), isDirectory: true)
        return CurlChecks(curl: windows.appending(path: "System32/curl.exe"))
    }
}
#endif
