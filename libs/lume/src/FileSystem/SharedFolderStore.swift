import Foundation

/// The host folders the user chose to share with each VM, kept in this host's
/// Lume settings. A VM directory may come from someone else, so nothing in it
/// can grant access to a host folder.
struct SharedFolderStore: Sendable {
    let directory: URL

    static let host = SharedFolderStore(
        directory: LumeLayout.current.configDir
            .appendingPathComponent("shared-folders", isDirectory: true))

    func load(for vm: VMDirectory) throws -> [SharedDirectory] {
        guard let file = recordFile(for: vm) else { return [] }
        do {
            return try JSONDecoder().decode([SharedDirectory].self, from: Data(contentsOf: file))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return []
        }
    }

    func remember(_ folder: SharedDirectory, for vm: VMDirectory) throws {
        guard let file = recordFile(for: vm) else {
            throw CocoaError(.featureUnsupported)
        }
        var folders = try load(for: vm)
        if let index = folders.firstIndex(where: { $0.isSameDirectory(as: folder) }) {
            folders[index] = folder
        } else {
            folders.append(folder)
        }
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(folders).write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    /// The record is tied to the directory itself, not its path: it survives a
    /// rename, and a copy, a clone or a new VM with the old name starts without
    /// one. Nil on a volume that has no lasting file identities.
    private func recordFile(for vm: VMDirectory) -> URL? {
        let url = URL(fileURLWithPath: vm.canonicalPath, isDirectory: true)
        var info = stat()
        guard stat(url.path, &info) == 0,
            let volume = try? url.resourceValues(forKeys: [
                .volumeUUIDStringKey, .volumeSupportsPersistentIDsKey,
            ]),
            volume.volumeSupportsPersistentIDs == true, let uuid = volume.volumeUUIDString
        else { return nil }
        let created = info.st_birthtimespec
        return directory.appendingPathComponent(
            "\(uuid)-\(info.st_ino)-\(created.tv_sec)-\(created.tv_nsec).json")
    }
}
