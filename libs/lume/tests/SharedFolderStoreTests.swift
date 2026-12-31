import Foundation
import Testing

@testable import lume

@Test("Remembered folders follow a renamed VM and never come from its directory")
func sharedFolderStoreIdentity() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let vmURL = root.appendingPathComponent("vm", isDirectory: true)
    let folder = root.appendingPathComponent("Folder", isDirectory: true)
    for url in [vmURL, folder] {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
    let store = SharedFolderStore(directory: root.appendingPathComponent("settings"))
    func vm(_ url: URL) -> VMDirectory { VMDirectory(Path(url.path), sharedFolderStore: store) }
    let share = SharedDirectory(hostPath: folder.path, tag: "tag", readOnly: false)

    // A record that arrives inside a VM directory grants nothing.
    try JSONEncoder().encode([share]).write(to: vmURL.appendingPathComponent("shared-folders.json"))
    #expect(try vm(vmURL).loadSharedFolders().isEmpty)

    try vm(vmURL).rememberSharedFolder(share)
    let link = root.appendingPathComponent("link")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder)
    try vm(vmURL).rememberSharedFolder(SharedDirectory(hostPath: link.path, tag: "tag", readOnly: true))
    let saved = try vm(vmURL).loadSharedFolders()
    #expect(saved.count == 1)
    #expect(saved.first?.readOnly == true)

    let renamed = root.appendingPathComponent("renamed", isDirectory: true)
    try FileManager.default.moveItem(at: vmURL, to: renamed)
    #expect(try vm(renamed).loadSharedFolders().count == 1)
    try FileManager.default.copyItem(at: renamed, to: vmURL)
    #expect(try vm(vmURL).loadSharedFolders().isEmpty)

    let record = try #require(
        FileManager.default.contentsOfDirectory(atPath: store.directory.path).first)
    let mode = try FileManager.default.attributesOfItem(
        atPath: store.directory.appendingPathComponent(record).path)[.posixPermissions] as? Int
    #expect(mode == 0o600)

    // Another directory at the folder's path does not get its access, and the
    // chosen one has it again when it is back.
    let moved = root.appendingPathComponent("moved")
    try FileManager.default.moveItem(at: folder, to: moved)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    #expect(try vm(renamed).loadSharedFolders().isEmpty)
    try FileManager.default.removeItem(at: folder)
    try FileManager.default.moveItem(at: moved, to: folder)
    #expect(try vm(renamed).loadSharedFolders().count == 1)

    // Nor does one whose identity was never recorded.
    let file = store.directory.appendingPathComponent(record)
    var grants = try #require(
        JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [[String: Any]])
    #expect(grants[0].removeValue(forKey: "identity") is String)
    try JSONSerialization.data(withJSONObject: grants).write(to: file)
    #expect(try vm(renamed).loadSharedFolders().isEmpty)
}
