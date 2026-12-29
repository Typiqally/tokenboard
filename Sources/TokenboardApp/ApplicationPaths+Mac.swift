import Foundation
import TokenboardAppLogic

extension ApplicationPaths {
    static func resolve(fileManager: FileManager = .default) throws -> ApplicationPaths {
        let root = try fileManager.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        return ApplicationPaths(root: root.standardizedFileURL)
    }
}
