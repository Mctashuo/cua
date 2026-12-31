import Foundation

/// The host folders the user chose to share with each VM, kept in this host's
/// Lume settings. A VM directory may come from someone else, so nothing in it
/// can grant access to a host folder.
struct SharedFolderStore: Sendable {
    let directory: URL

    /// Not a valid VM name: a source build keeps its settings beside its VMs.
    static let directoryName = ".shared-folders"

    static let host = SharedFolderStore(
        directory: LumeLayout.current.configDir
            .appendingPathComponent(directoryName, isDirectory: true))

    private struct Grant: Codable {
        let folder: SharedDirectory
        /// The directory the user chose, whatever its path names later.
        let identity: String?
    }

    /// The folders chosen for the VM. One whose path now leads to another
    /// directory is left out; one that is not there is included.
    func load(for vm: VMDirectory) throws -> [SharedDirectory] {
        guard let file = recordFile(for: vm) else { return [] }
        return try grants(in: file).filter {
            !FileManager.default.fileExists(atPath: $0.folder.hostPath)
                || ($0.identity != nil && Self.identity(of: $0.folder.hostPath) == $0.identity)
        }.map(\.folder)
    }

    func remember(_ folder: SharedDirectory, for vm: VMDirectory) throws {
        guard let file = recordFile(for: vm), let identity = Self.identity(of: folder.hostPath)
        else {
            throw CocoaError(.featureUnsupported)
        }
        var grants = try grants(in: file)
        let grant = Grant(folder: folder, identity: identity)
        if let index = grants.firstIndex(where: { $0.folder.isSameDirectory(as: folder) }) {
            grants[index] = grant
        } else {
            grants.append(grant)
        }
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(grants).write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    private func grants(in file: URL) throws -> [Grant] {
        do {
            return try JSONDecoder().decode([Grant].self, from: Data(contentsOf: file))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return []
        }
    }

    /// The record is tied to the directory itself, not its path: it survives a
    /// rename, and a copy, a clone or a new VM with the old name starts without
    /// one.
    private func recordFile(for vm: VMDirectory) -> URL? {
        Self.identity(of: vm.canonicalPath).map {
            directory.appendingPathComponent("\($0).json")
        }
    }

    /// Names the directory at `path` for good. Nil on a volume that has no
    /// lasting file identities.
    private static func identity(of path: String) -> String? {
        let url = URL(fileURLWithPath: path, isDirectory: true).resolvingSymlinksInPath()
        var info = stat()
        guard stat(url.path, &info) == 0,
            let volume = try? url.resourceValues(forKeys: [
                .volumeUUIDStringKey, .volumeSupportsPersistentIDsKey,
            ]),
            volume.volumeSupportsPersistentIDs == true, let uuid = volume.volumeUUIDString
        else { return nil }
        let created = info.st_birthtimespec
        return "\(uuid)-\(info.st_ino)-\(created.tv_sec)-\(created.tv_nsec)"
    }
}
