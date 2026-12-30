import Foundation

struct PricingCatalogOpenedFile: Sendable {
    let data: Data
}

protocol PricingCatalogFileSystem: AnyObject, Sendable {
    func open(rootPath: String) throws
    func close()
    func duplicatePricingDescriptor() throws -> Int32
    func readIfPresent(name: String) throws -> PricingCatalogOpenedFile?
    func replaceCanonical(_ data: Data, name: String) throws
    func installCanonicalIfAbsent(_ data: Data, name: String) throws -> Bool
}

final class LocalPricingCatalogFileSystem: PricingCatalogFileSystem, @unchecked Sendable {
    /// The longest name macOS, Linux and Windows all take.
    private static let maximumNameBytes = 255

    private let lock = NSLock()
    private let directorySync: @Sendable (Int32) -> Int32
    private var pricingDescriptor: Int32?

    init(directorySync: @escaping @Sendable (Int32) -> Int32 = { SystemCall.sync($0) }) {
        self.directorySync = directorySync
    }

    deinit { close() }

    func open(rootPath: String) throws {
        guard LocalPath.isAbsolute(rootPath), !rootPath.utf8.contains(0) else {
            throw PricingCatalogError.invalidApplicationSupportDirectory
        }
        if lock.withLock({ pricingDescriptor != nil }) { return }

        if !FileManager.default.fileExists(atPath: rootPath) {
            do {
                try FileManager.default.createDirectory(
                    at: URL(fileURLWithPath: rootPath, isDirectory: true),
                    withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700]
                )
            } catch {
                throw PricingCatalogError.fileOperationFailed(
                    "could not create application support directory"
                )
            }
        }

        let root = SystemCall.openDirectory(rootPath)
        guard root >= 0 else {
            throw PricingCatalogError.insecureManagedDirectory("Application Support")
        }
        defer { SystemCall.close(root) }
        guard let rootStatus = SystemCall.information(of: root),
              rootStatus.kind == .directory,
              rootStatus.isOwnedByCurrentUser else {
            throw PricingCatalogError.insecureManagedDirectory("Application Support")
        }

        let pricing = try createAndOpenDirectory(parent: root, name: "Pricing")
        let installed = lock.withLock { () -> Bool in
            guard pricingDescriptor == nil else { return false }
            pricingDescriptor = pricing
            return true
        }
        if !installed { SystemCall.close(pricing) }
    }

    func close() {
        let closing = lock.withLock { () -> Int32? in
            defer { pricingDescriptor = nil }
            return pricingDescriptor
        }
        if let closing { SystemCall.close(closing) }
    }

    func duplicatePricingDescriptor() throws -> Int32 {
        let descriptor = try pricing()
        let duplicate = SystemCall.duplicate(descriptor)
        guard duplicate >= 0 else {
            throw PricingCatalogError.couldNotMonitor(errno)
        }
        return duplicate
    }

    func readIfPresent(name: String) throws -> PricingCatalogOpenedFile? {
        try validate(name: name)
        let directory = try pricing()
        let file = SystemCall.openFile(name, in: directory)
        if file < 0, errno == ENOENT { return nil }
        guard file >= 0 else { throw PricingCatalogError.catalogUnavailable }
        defer { SystemCall.close(file) }

        guard let initialStatus = SystemCall.information(of: file) else {
            throw PricingCatalogError.catalogUnavailable
        }
        guard initialStatus.kind == .regular else {
            throw PricingCatalogError.catalogNotRegularFile
        }
        guard initialStatus.linkCount == 1 else {
            throw PricingCatalogError.catalogHasMultipleLinks
        }
        guard initialStatus.isOwnedByCurrentUser,
              SystemCall.setAccess(.readWrite, of: file) == 0 else {
            throw PricingCatalogError.catalogUnavailable
        }
        guard let status = SystemCall.information(of: file),
              status.permissions & 0o777 == OwnerAccess.readWrite.rawValue else {
            throw PricingCatalogError.catalogUnavailable
        }
        guard status.size >= 0, status.size <= PricingCatalogLoader.maximumBytes else {
            throw PricingCatalogError.catalogTooLarge
        }

        var data = Data()
        data.reserveCapacity(Int(status.size))
        do {
            try BoundedDescriptorRead.consume(
                descriptor: file,
                exactByteCount: status.size
            ) { data.append($0) }
        } catch is BoundedDescriptorReadError {
            throw PricingCatalogError.catalogUnavailable
        }
        guard let after = SystemCall.information(of: file), after.isUnchanged(since: status) else {
            throw PricingCatalogError.catalogUnavailable
        }
        return PricingCatalogOpenedFile(data: data)
    }

    func replaceCanonical(_ data: Data, name: String) throws {
        try validate(name: name)
        let directory = try pricing()
        try requireAbsentOrRegular(directory: directory, name: name)
        let temporary = try writeTemporaryCanonical(data, directory: directory)
        var installed = false
        defer { if !installed { _ = SystemCall.remove(temporary, in: directory) } }
        guard SystemCall.rename(in: directory, from: temporary, to: name) == 0 else {
            throw PricingCatalogError.fileOperationFailed("could not replace pricing catalog")
        }
        installed = true
        try sync(directory: directory)
    }

    func installCanonicalIfAbsent(_ data: Data, name: String) throws -> Bool {
        try validate(name: name)
        let directory = try pricing()
        let temporary = try writeTemporaryCanonical(data, directory: directory)
        var installed = false
        defer { if !installed { _ = SystemCall.remove(temporary, in: directory) } }
        if SystemCall.renameExclusively(in: directory, from: temporary, to: name) != 0 {
            if errno == EEXIST { return false }
            throw PricingCatalogError.fileOperationFailed("could not install pricing catalog")
        }
        installed = true
        try sync(directory: directory)
        return true
    }

    private func createAndOpenDirectory(parent: Int32, name: String) throws -> Int32 {
        if SystemCall.createDirectory(name, in: parent) != 0, errno != EEXIST {
            throw PricingCatalogError.insecureManagedDirectory(name)
        }
        let descriptor = SystemCall.openDirectory(name, in: parent)
        guard descriptor >= 0 else {
            throw PricingCatalogError.insecureManagedDirectory(name)
        }
        guard SystemCall.setAccess(.directory, of: descriptor) == 0,
              let status = SystemCall.information(of: descriptor),
              status.kind == .directory,
              status.isOwnedByCurrentUser,
              status.permissions & 0o777 == OwnerAccess.directory.rawValue else {
            SystemCall.close(descriptor)
            throw PricingCatalogError.insecureManagedDirectory(name)
        }
        return descriptor
    }

    private func pricing() throws -> Int32 {
        guard let descriptor = lock.withLock({ pricingDescriptor }) else {
            throw PricingCatalogError.fileOperationFailed("pricing catalog is not open")
        }
        return descriptor
    }

    private func validate(name: String) throws {
        guard LocalPath.isSingleComponent(name), name.utf8.count <= Self.maximumNameBytes else {
            throw PricingCatalogError.fileOperationFailed("invalid managed filename")
        }
    }

    private func requireAbsentOrRegular(directory: Int32, name: String) throws {
        if let status = SystemCall.information(of: name, in: directory) {
            guard status.isUnsharedRegularFile else {
                throw PricingCatalogError.fileOperationFailed(
                    "pricing catalog destination is not a regular file"
                )
            }
        } else if errno != ENOENT {
            throw PricingCatalogError.fileOperationFailed("could not inspect pricing catalog")
        }
    }

    private func writeTemporaryCanonical(_ data: Data, directory: Int32) throws -> String {
        let name = ".tokenboard-pricing-\(UUID().uuidString).tmp"
        let file = SystemCall.createFile(name, in: directory)
        guard file >= 0 else {
            throw PricingCatalogError.fileOperationFailed("could not create temporary catalog")
        }
        var shouldRemove = true
        defer {
            SystemCall.close(file)
            if shouldRemove { _ = SystemCall.remove(name, in: directory) }
        }
        try data.withUnsafeBytes { rawBuffer in
            var offset = 0
            while offset < rawBuffer.count {
                let result = SystemCall.write(
                    file,
                    rawBuffer.baseAddress!.advanced(by: offset),
                    rawBuffer.count - offset
                )
                if result < 0, errno == EINTR { continue }
                guard result > 0 else {
                    throw PricingCatalogError.fileOperationFailed("could not write temporary catalog")
                }
                offset += result
            }
        }
        guard SystemCall.sync(file) == 0 else {
            throw PricingCatalogError.fileOperationFailed("could not sync temporary catalog")
        }
        shouldRemove = false
        return name
    }

    private func sync(directory: Int32) throws {
        guard directorySync(directory) == 0 else {
            throw PricingCatalogError.fileOperationFailed("could not sync pricing directory")
        }
    }
}
