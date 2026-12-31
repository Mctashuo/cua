import Foundation
import Testing
import Virtualization

@testable import lume

private enum PresenterTestError: Error {
  case showFailed
}

@MainActor
private final class MockDisplayPresenter: VMDisplayPresenter {
  private(set) var showCount = 0
  private(set) var hideCount = 0
  private(set) var lastContext: VMDisplayContext?
  var showError: Error?
  var acceptsClipboardShortcuts = false
  private(set) var clipboardShortcuts: [Character] = []

  func sendGuestClipboardShortcut(_ character: Character) throws -> Bool {
    guard acceptsClipboardShortcuts else { return false }
    clipboardShortcuts.append(character)
    return true
  }

  func show(context: VMDisplayContext) async throws {
    showCount += 1
    lastContext = context
    if let showError { throw showError }
  }

  func hide() {
    hideCount += 1
  }
}

@MainActor
@Test("Native clipboard shortcuts bypass the VNC server and retain headless fallback")
func nativeClipboardShortcutsBypassVNC() async throws {
  let (root, _, context) = try makeDisplayTestDirectory()
  defer { try? FileManager.default.removeItem(at: root) }
  let service = MockVMVirtualizationService()
  let vnc = MockVNCService(vmDirectory: context.dir)
  let presenter = MockDisplayPresenter()
  presenter.acceptsClipboardShortcuts = true
  let vm = MockVM(
    vmDirContext: context,
    virtualizationServiceFactory: { _ in service },
    vncServiceFactory: { _ in vnc },
    displayPresenterFactory: { _, _ in presenter }
  )
  let runTask = Task { try await vm.run(displayMode: .native, sharedDirectories: [], mount: nil) }
  try await waitUntil { presenter.showCount == 1 }
  try await vm.sendGuestClipboardShortcut("c")
  try await vm.sendGuestClipboardShortcut("v")
  #expect(presenter.clipboardShortcuts == ["c", "v"])
  #expect(vnc.inputConnectCount == 0)

  presenter.acceptsClipboardShortcuts = false
  try await vm.sendGuestClipboardShortcut("c")
  #expect(vnc.inputConnectCount == 1)
  #expect(vnc.inputCharacters == ["c"])
  service.simulateGuestStop()
  try await runTask.value
}

private func makeDisplayTestDirectory() throws -> (URL, VMDirectory, VMDirContext) {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  // Beside the VM directory's files only in this test; hosts keep it apart.
  let directory = VMDirectory(
    Path(root.path),
    sharedFolderStore: SharedFolderStore(directory: root.appendingPathComponent("host-settings")))
  try Data(repeating: 0, count: 1024).write(to: directory.diskPath.url)
  try Data(repeating: 0, count: 1024).write(to: directory.nvramPath.url)

  var config = try VMConfig(
    os: "mock-os",
    cpuCount: 1,
    memorySize: 1024,
    diskSize: 1024,
    display: "1024x768"
  )
  config.setMacAddress("00:11:22:33:44:55")
  try directory.saveConfig(config)
  try Data().write(to: directory.dir.file(".initialized").url)

  return (
    root,
    directory,
    VMDirContext(
      dir: directory,
      config: config,
      home: Home(fileManager: .default),
      storage: nil
    )
  )
}

@MainActor
private func waitUntil(
  timeout: Duration = .seconds(2),
  _ condition: @escaping @MainActor () -> Bool
) async throws {
  let clock = ContinuousClock()
  let deadline = clock.now.advanced(by: timeout)
  while !condition() {
    guard clock.now < deadline else {
      Issue.record("Timed out waiting for asynchronous VM state")
      return
    }
    try await Task.sleep(for: .milliseconds(10))
  }
}

@MainActor
@Test("Folders selected in the viewer are attached to the next VM run with their saved access modes")
func nativeSharedFoldersAreRemembered() async throws {
  let (root, directory, context) = try makeDisplayTestDirectory()
  defer { try? FileManager.default.removeItem(at: root) }

  let readOnly = root.appendingPathComponent("read-only", isDirectory: true)
  let writable = root.appendingPathComponent("writable", isDirectory: true)
  let overridden = root.appendingPathComponent("overridden", isDirectory: true)
  let unavailable = root.appendingPathComponent("unavailable", isDirectory: true)
  for folder in [readOnly, writable, overridden, unavailable] {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
  }
  let tag = VZVirtioFileSystemDeviceConfiguration.macOSGuestAutomountTag
  let transient = SharedDirectory(hostPath: root.path, tag: tag, readOnly: true)
  let presenter = MockDisplayPresenter()
  let firstService = MockVMVirtualizationService()
  let firstVM = MockVM(
    vmDirContext: context,
    virtualizationServiceFactory: { _ in firstService },
    vncServiceFactory: { MockVNCService(vmDirectory: $0) },
    displayPresenterFactory: { _, _ in presenter }
  )
  let firstRun = Task {
    try await firstVM.run(displayMode: .native, sharedDirectories: [transient], mount: nil)
  }
  defer { firstRun.cancel() }
  try await waitUntil { presenter.showCount == 1 }
  let share = try #require(presenter.lastContext?.addSharedFolder)
  try await share(readOnly, true)
  try await share(writable, true)
  try await share(writable, false)
  try await share(overridden, true)
  try await share(unavailable, true)

  // A folder replaced while the VM runs is not shared again under its path.
  let moved = root.appendingPathComponent("moved")
  try FileManager.default.moveItem(at: unavailable, to: moved)
  try FileManager.default.createDirectory(at: unavailable, withIntermediateDirectories: false)
  try await share(overridden, true)
  #expect(!firstService.sharedDirectories.contains { $0.hostPath == unavailable.path })
  #expect(firstService.sharedDirectories.contains { $0.hostPath == writable.path })

  await firstService.configure(shouldFail: true, error: PresenterTestError.showFailed)
  await #expect(throws: PresenterTestError.self) { try await share(readOnly, false) }
  firstService.simulateGuestStop()
  try await firstRun.value
  try FileManager.default.removeItem(at: unavailable)

  let secondPresenter = MockDisplayPresenter()
  let secondService = MockVMVirtualizationService()
  var startupShares: [SharedDirectory]?
  let secondVM = MockVM(
    vmDirContext: context,
    virtualizationServiceFactory: { configuration in
      startupShares = configuration.sharedDirectories
      return secondService
    },
    vncServiceFactory: { MockVNCService(vmDirectory: $0) },
    displayPresenterFactory: { _, _ in secondPresenter }
  )
  // A link names the same directory, so this run's mode still wins.
  let alias = root.appendingPathComponent("alias")
  try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: overridden)
  let override = SharedDirectory(hostPath: alias.path, tag: tag, readOnly: false)
  let secondRun = Task {
    try await secondVM.run(
      displayMode: .none, sharedDirectories: [override], mount: nil, vncPolicy: .disabled)
  }
  defer { secondRun.cancel() }
  try await waitUntil { secondPresenter.showCount == 1 }

  let expectedPaths = [alias.path, readOnly.path, writable.path]
  let expectedModes = [false, true, false]
  #expect(startupShares?.map(\.hostPath) == expectedPaths)
  #expect(startupShares?.map(\.readOnly) == expectedModes)
  #expect(startupShares?.allSatisfy { $0.tag == tag } == true)
  let session = try directory.loadSession()
  #expect(session.sharedDirectories?.map(\.hostPath) == expectedPaths)
  #expect(session.sharedDirectories?.map(\.readOnly) == expectedModes)
  let saved = try directory.loadSharedFolders()
  #expect(saved.first { $0.hostPath == overridden.path }?.readOnly == true)
  #expect(saved.contains { $0.hostPath == unavailable.path })

  secondService.simulateGuestStop()
  try await secondRun.value
}

@MainActor
@Test("Every display mode uses the selected presenter and cleans it up once")
func presenterSelectionAndGuestShutdownCleanup() async throws {
  for mode in DisplayMode.allCases {
    let (root, _, context) = try makeDisplayTestDirectory()
    defer { try? FileManager.default.removeItem(at: root) }

    let service = MockVMVirtualizationService()
    let vnc = MockVNCService(vmDirectory: context.dir)
    let presenter = MockDisplayPresenter()
    var selectedMode: DisplayMode?
    let vm = MockVM(
      vmDirContext: context,
      virtualizationServiceFactory: { _ in service },
      vncServiceFactory: { _ in vnc },
      displayPresenterFactory: { mode, _ in
        selectedMode = mode
        return presenter
      }
    )

    let runTask = Task {
      try await vm.run(displayMode: mode, sharedDirectories: [], mount: nil)
    }
    try await waitUntil { presenter.showCount == 1 }
    service.simulateGuestStop()
    try await runTask.value

    #expect(selectedMode == mode)
    #expect(presenter.showCount == 1)
    #expect(presenter.hideCount == 1)
    #expect(presenter.lastContext?.copyFilesToGuestDesktop != nil)
    #expect(vnc.startCallCount == 1)
    #expect(vnc.stopCallCount == 1)
    #expect(service.stopCallCount == 0)
  }
}

@MainActor
@Test("Fatal guest stop releases presenter and VNC resources")
func fatalGuestStopCleanup() async throws {
  let (root, _, context) = try makeDisplayTestDirectory()
  defer { try? FileManager.default.removeItem(at: root) }

  let service = MockVMVirtualizationService()
  let vnc = MockVNCService(vmDirectory: context.dir)
  let presenter = MockDisplayPresenter()
  let vm = MockVM(
    vmDirContext: context,
    virtualizationServiceFactory: { _ in service },
    vncServiceFactory: { _ in vnc },
    displayPresenterFactory: { _, _ in presenter }
  )

  let runTask = Task {
    try await vm.run(displayMode: .native, sharedDirectories: [], mount: nil)
  }
  try await waitUntil { presenter.showCount == 1 }
  service.simulateFatalStop()
  await #expect(throws: VMError.self) {
    try await runTask.value
  }

  #expect(service.stopCallCount == 0)
  #expect(presenter.hideCount == 1)
  #expect(vnc.stopCallCount == 1)
}

@MainActor
@Test("Native presenter creation failure stops the VM and releases session resources")
func presenterFailureCleanup() async throws {
  let (root, _, context) = try makeDisplayTestDirectory()
  defer { try? FileManager.default.removeItem(at: root) }

  let service = MockVMVirtualizationService()
  let vnc = MockVNCService(vmDirectory: context.dir)
  let presenter = MockDisplayPresenter()
  presenter.showError = PresenterTestError.showFailed
  let vm = MockVM(
    vmDirContext: context,
    virtualizationServiceFactory: { _ in service },
    vncServiceFactory: { _ in vnc },
    displayPresenterFactory: { _, _ in presenter }
  )

  await #expect(throws: PresenterTestError.self) {
    try await vm.run(displayMode: .native, sharedDirectories: [], mount: nil)
  }
  #expect(service.stopCallCount == 1)
  #expect(presenter.hideCount == 1)
  #expect(vnc.stopCallCount == 1)
}

@MainActor
@Test("Cancelling VM run stops the guest and cleans up exactly once")
func cancellationCleanup() async throws {
  let (root, _, context) = try makeDisplayTestDirectory()
  defer { try? FileManager.default.removeItem(at: root) }

  let service = MockVMVirtualizationService()
  let vnc = MockVNCService(vmDirectory: context.dir)
  let presenter = MockDisplayPresenter()
  let vm = MockVM(
    vmDirContext: context,
    virtualizationServiceFactory: { _ in service },
    vncServiceFactory: { _ in vnc },
    displayPresenterFactory: { _, _ in presenter }
  )

  let runTask = Task {
    try await vm.run(displayMode: .none, sharedDirectories: [], mount: nil)
  }
  try await waitUntil { presenter.showCount == 1 }
  runTask.cancel()
  await #expect(throws: CancellationError.self) {
    try await runTask.value
  }

  #expect(service.stopCallCount == 1)
  #expect(presenter.hideCount == 1)
  #expect(vnc.stopCallCount == 1)
}
