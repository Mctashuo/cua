import AppKit
import Foundation
import IOKit.hidsystem
import Virtualization

struct VMDisplayContext {
    let virtualMachine: VZVirtualMachine?
    /// Nil when the run started with `--vnc disabled`, which has no listener.
    let vncURL: String?
    let resolution: VMDisplayResolution
    let vmName: String
    let isMacOSGuest: Bool
    let resizeGuestDisplay: (@MainActor (CGSize) throws -> Void)?
    let copyFromGuest: (@MainActor () async throws -> Void)?
    let pasteIntoGuest: (@MainActor () async throws -> Void)?
    let addSharedFolder: (@MainActor (URL, Bool) async throws -> Void)?
    let copyFilesToGuestDesktop: (@MainActor ([URL]) async throws -> Void)?

    init(
        virtualMachine: VZVirtualMachine?,
        vncURL: String?,
        resolution: VMDisplayResolution,
        vmName: String = "Lume VM",
        isMacOSGuest: Bool = false,
        resizeGuestDisplay: (@MainActor (CGSize) throws -> Void)? = nil,
        copyFromGuest: (@MainActor () async throws -> Void)? = nil,
        pasteIntoGuest: (@MainActor () async throws -> Void)? = nil,
        addSharedFolder: (@MainActor (URL, Bool) async throws -> Void)? = nil,
        copyFilesToGuestDesktop: (@MainActor ([URL]) async throws -> Void)? = nil
    ) {
        self.virtualMachine = virtualMachine
        self.vncURL = vncURL
        self.resolution = resolution
        self.vmName = vmName
        self.isMacOSGuest = isMacOSGuest
        self.resizeGuestDisplay = resizeGuestDisplay
        self.copyFromGuest = copyFromGuest
        self.pasteIntoGuest = pasteIntoGuest
        self.addSharedFolder = addSharedFolder
        self.copyFilesToGuestDesktop = copyFilesToGuestDesktop
    }
}

/// Presents a local view of a VM without owning its lifecycle or remote display service.
@MainActor
protocol VMDisplayPresenter: AnyObject {
    func show(context: VMDisplayContext) async throws
    func virtualMachineDidStart()
    func sendGuestClipboardShortcut(_ character: Character) throws -> Bool
    func hide()
}

extension VMDisplayPresenter {
    func virtualMachineDidStart() {}
    func sendGuestClipboardShortcut(_ character: Character) throws -> Bool { false }
}

@MainActor
final class NoDisplayPresenter: VMDisplayPresenter {
    func show(context: VMDisplayContext) async throws {}
    func hide() {}
}

@MainActor
final class VNCClientPresenter: VMDisplayPresenter {
    private let vncService: VNCService

    init(vncService: VNCService) {
        self.vncService = vncService
    }

    func show(context: VMDisplayContext) async throws {
        guard let vncURL = context.vncURL else {
            throw VMError.vncNotConfigured
        }
        try await vncService.openClient(url: vncURL)
    }

    func hide() {}
}

enum VMDisplayPresenterError: LocalizedError {
    case virtualMachineUnavailable
    case applicationSetupFailed
    case keyboardEventUnavailable

    var errorDescription: String? {
        switch self {
        case .virtualMachineUnavailable:
            return "The native display requires a Virtualization.framework virtual machine."
        case .applicationSetupFailed:
            return "Failed to initialize the native display application."
        case .keyboardEventUnavailable:
            return "Could not send the clipboard shortcut to the native VM display."
        }
    }
}

enum NativeClipboardShortcut {
    case copy
    case paste

    static func matching(_ event: NSEvent) -> Self? {
        guard !event.isARepeat,
            event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command
        else { return nil }
        switch event.keyCode {
        case 8: return .copy
        case 9: return .paste
        default: return nil
        }
    }
}

@MainActor
enum GuestClipboardKeyboard {
    static func events(for character: Character, windowNumber: Int) throws -> [NSEvent] {
        let keyCode: UInt16
        switch character {
        case "c": keyCode = 8
        case "v": keyCode = 9
        default: throw VMDisplayPresenterError.keyboardEventUnavailable
        }
        let key = String(character)
        // Virtualization distinguishes left and right modifier keys. The generic
        // Command flag alone does not press either guest Command key.
        let commandFlags = NSEvent.ModifierFlags.command.union(
            NSEvent.ModifierFlags(rawValue: UInt(NX_DEVICELCMDKEYMASK))
        )
        let specifications: [(NSEvent.EventType, NSEvent.ModifierFlags, UInt16, String)] = [
            (.flagsChanged, commandFlags, 55, ""),
            (.keyDown, commandFlags, keyCode, key),
            (.keyUp, commandFlags, keyCode, key),
            (.flagsChanged, [], 55, ""),
        ]
        return try specifications.map { type, flags, code, characters in
            guard let event = NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: flags,
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: windowNumber, context: nil,
                characters: characters, charactersIgnoringModifiers: characters,
                isARepeat: false, keyCode: code
            ) else {
                throw VMDisplayPresenterError.keyboardEventUnavailable
            }
            return event
        }
    }
}

@MainActor
enum NativeVMDisplayLayout {
    static func embed(_ view: VZVirtualMachineView, in container: NSView) {
        view.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            view.topAnchor.constraint(equalTo: container.topAnchor),
            view.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
    }
}

@MainActor
enum NativeFileDrop {
    static func fileURLs(from pasteboard: NSPasteboard) -> [URL] {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [
            .urlReadingFileURLsOnly: true
        ]
        let objects = pasteboard.readObjects(
            forClasses: [NSURL.self],
            options: options
        ) as? [NSURL]
        return (objects ?? []).map { $0 as URL }.filter(\.isFileURL)
    }
}

@MainActor
final class NativeVirtualMachineView: VZVirtualMachineView {
    var onSwipe: ((NativeTrackpadSwipe.Action) -> Void)?
    var swipeTracker = NativeTrackpadSwipe()
    private(set) var captureSwipes = false
    private(set) var forwardsAdvancedGestures = true

    func configureInputCapture(active: Bool, advancedGestures: Bool, isMacOSGuest: Bool) {
        capturesSystemKeys = active
        forwardsAdvancedGestures = !active || advancedGestures
        captureSwipes = active && advancedGestures && isMacOSGuest
        swipeTracker = NativeTrackpadSwipe()
        if captureSwipes {
            allowedTouchTypes.insert(.indirect)
        } else {
            allowedTouchTypes.remove(.indirect)
        }
    }

    fileprivate var onClipboardShortcut: ((NativeClipboardShortcut) -> Bool)?
    var onKeyboardFocusGained: (() -> Void)?
    var onKeyboardFocusLost: (() -> Void)?
    var onFileDragEntered: (() -> Void)?
    var canAcceptFileDrop: (() -> Bool)?
    var onFileDrop: (([URL]) -> Bool)?
    private var cachedDragSequenceNumber: Int?
    private var cachedDragURLs: [URL] = []

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        registerForDraggedTypes([.fileURL])
    }

    override func keyDown(with event: NSEvent) {
        if handleFullScreenShortcut(event) { return }
        if let shortcut = NativeClipboardShortcut.matching(event),
            onClipboardShortcut?(shortcut) == true {
            return
        }
        super.keyDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if handleFullScreenShortcut(event) { return true }
        return super.performKeyEquivalent(with: event)
    }

    private func handleFullScreenShortcut(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, event.keyCode == 3,
            event.modifierFlags.intersection([.command, .control, .option, .shift])
                == [.command, .control], let window
        else { return false }
        // Virtualization can consume key equivalents before the host menu sees
        // them. Keep the fullscreen escape available without forwarding it.
        if !event.isARepeat { window.toggleFullScreen(nil) }
        return true
    }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { onKeyboardFocusGained?() }
        return accepted
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { onKeyboardFocusLost?() }
        return resigned
    }

    func deliverCapturedKey(_ event: NSEvent) {
        // Bypass host menus and clipboard synchronization while captured.
        switch event.type {
        case .keyDown: super.keyDown(with: event)
        case .keyUp: super.keyUp(with: event)
        case .flagsChanged: super.flagsChanged(with: event)
        default: break
        }
    }

    func sendGuestClipboardShortcut(_ character: Character) throws {
        guard let window, virtualMachine != nil else {
            throw VMDisplayPresenterError.virtualMachineUnavailable
        }
        window.makeFirstResponder(self)
        for event in try GuestClipboardKeyboard.events(
            for: character, windowNumber: window.windowNumber
        ) {
            // Deliver to Virtualization's view directly. Calling our override
            // would recursively start another host clipboard operation.
            switch event.type {
            case .flagsChanged: super.flagsChanged(with: event)
            case .keyDown: super.keyDown(with: event)
            case .keyUp: super.keyUp(with: event)
            default: break
            }
        }
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard onFileDrop != nil, canAcceptFileDrop?() != false,
            !fileURLs(from: sender).isEmpty
        else {
            return []
        }
        onFileDragEntered?()
        return .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard onFileDrop != nil, canAcceptFileDrop?() != false,
            !fileURLs(from: sender).isEmpty
        else {
            return []
        }
        return .copy
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = fileURLs(from: sender)
        defer { resetCachedDrag() }
        guard !urls.isEmpty, let onFileDrop else { return false }
        return onFileDrop(urls)
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        resetCachedDrag()
    }

    override func concludeDragOperation(_ sender: NSDraggingInfo?) {
        resetCachedDrag()
    }

    private func fileURLs(from sender: NSDraggingInfo) -> [URL] {
        let sequenceNumber = sender.draggingSequenceNumber
        if cachedDragSequenceNumber == sequenceNumber {
            return cachedDragURLs
        }
        cachedDragSequenceNumber = sequenceNumber
        cachedDragURLs = NativeFileDrop.fileURLs(from: sender.draggingPasteboard)
        return cachedDragURLs
    }

    private func resetCachedDrag() {
        cachedDragSequenceNumber = nil
        cachedDragURLs = []
    }
}

// Capture status is displayed over the guest. Keep clicks and gestures
// targeting the VM even while the overlay fades away.
private final class NativeDisplayOverlay: NSVisualEffectView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private extension NSToolbarItem.Identifier {
    static let lumeCopy = NSToolbarItem.Identifier("ai.cua.lume.native.copy")
    static let lumePaste = NSToolbarItem.Identifier("ai.cua.lume.native.paste")
    static let lumeShareFolder = NSToolbarItem.Identifier("ai.cua.lume.native.share-folder")
    static let lumeCaptureInput = NSToolbarItem.Identifier("ai.cua.lume.native.capture-input")
}

/// An in-process AppKit window attached to the VZVirtualMachine owned by Lume.
/// Closing this window only detaches the view; it never stops the guest.
@MainActor
final class NativeVMDisplayPresenter: NSObject, VMDisplayPresenter, NSWindowDelegate,
    NSApplicationDelegate, NSToolbarDelegate
{
    private var window: NativeVMDisplayWindow?
    private var machineView: NativeVirtualMachineView?
    private weak var virtualMachine: VZVirtualMachine?
    private var overlayView: NSVisualEffectView?
    private var overlayLabel: NSTextField?
    private var overlayTask: Task<Void, Never>?
    private var resolution = VMDisplayResolution(string: "1024x768")!
    private var vmName = "Lume VM"
    private var resizeGuestDisplay: (@MainActor (CGSize) throws -> Void)?
    private var displayResizeTask: Task<Void, Never>?
    private var isTransitioningFullScreen = false
    private var copyFromGuestAction: (@MainActor () async throws -> Void)?
    private var pasteIntoGuestAction: (@MainActor () async throws -> Void)?
    private var addSharedFolderAction: (@MainActor (URL, Bool) async throws -> Void)?
    private var copyFilesToGuestDesktopAction: (@MainActor ([URL]) async throws -> Void)?
    private var fileDropTask: Task<Void, Never>?
    private var fileDropInProgress = false
    private var clipboardActionTask: Task<Void, Never>?
    private var clipboardActionInProgress = false
    private var clipboardToolbarItems: [NSToolbarItem] = []
    private var captureInputItem: NSMenuItem?
    private var captureInputToolbarItem: NSMenuToolbarItem?
    private let exclusiveTrackpad = ExclusiveTrackpad()
    // Every open viewer shares these settings, so none keeps a copy.
    private static let automaticCapturePreference = "AutomaticallyCaptureInputInFullScreen"
    private var automaticCaptureEnabled: Bool {
        get { preferences.object(forKey: Self.automaticCapturePreference) as? Bool ?? true }
        set { preferences.set(newValue, forKey: Self.automaticCapturePreference) }
    }
    private static let exclusivePreference = "ExclusiveTrackpadMode"
    private var exclusiveEnabled: Bool {
        get { preferences.bool(forKey: Self.exclusivePreference) }
        set { preferences.set(newValue, forKey: Self.exclusivePreference) }
    }
    private var isMacOSGuest = false
    private static let gesturePreference = "CaptureAdvancedTrackpadGestures"
    private let preferences: UserDefaults
    private var advancedGestures: Bool {
        get { preferences.object(forKey: Self.gesturePreference) as? Bool ?? true }
        set { preferences.set(newValue, forKey: Self.gesturePreference) }
    }
    private var showWindowItem: NSMenuItem?
    private var ownsApplicationRunLoop = false
    private let keyboardCapture = NativeKeyboardCapture()
    private var keyboardCaptureFocus = NativeKeyboardCaptureFocus()

    init(preferences: UserDefaults = .standard) {
        self.preferences = preferences
        super.init()
        exclusiveTrackpad.onChange = { [weak self] state in
            self?.updateCaptureSubtitle()
            switch state {
            case .unavailable:
                self?.showOverlay("Exclusive mode unavailable — using normal capture")
            case .restoreFailed:
                self?.showOverlay("Couldn’t restore gestures. Reopen Lume.", automaticallyHides: false)
            default: break
            }
        }
    }

    func sendGuestClipboardShortcut(_ character: Character) throws -> Bool {
        guard let machineView else {
            throw VMDisplayPresenterError.virtualMachineUnavailable
        }
        try machineView.sendGuestClipboardShortcut(character)
        return true
    }

    func show(context: VMDisplayContext) async throws {
        guard let virtualMachine = context.virtualMachine else {
            throw VMDisplayPresenterError.virtualMachineUnavailable
        }

        self.virtualMachine = virtualMachine
        resolution = context.resolution
        vmName = context.vmName
        isMacOSGuest = context.isMacOSGuest
        resizeGuestDisplay = context.resizeGuestDisplay
        copyFromGuestAction = context.copyFromGuest
        pasteIntoGuestAction = context.pasteIntoGuest
        addSharedFolderAction = context.addSharedFolder
        copyFilesToGuestDesktopAction = context.copyFilesToGuestDesktop

        let application = NSApplication.shared
        if application.activationPolicy() != .regular {
            guard application.setActivationPolicy(.regular) else {
                throw VMDisplayPresenterError.applicationSetupFailed
            }
        }
        application.delegate = self
        application.dockTile.badgeLabel = vmName
        application.dockTile.display()
        if !application.isRunning && !NativeApplicationLoop.isActive {
            application.finishLaunching()
        }

        installMenu(in: application)
        createWindowIfNeeded()
        attachAndShow()
        NativeApplicationLoop.nativeWindowDidOpen()
    }

    func virtualMachineDidStart() {
        guard !NativeApplicationLoop.isActive else { return }

        // Fallback for callers that invoke Run directly instead of using Lume.main.
        if !NSApplication.shared.isRunning {
            ownsApplicationRunLoop = true
            DispatchQueue.main.async { [weak self] in
                guard self?.ownsApplicationRunLoop == true else { return }
                NSApplication.shared.run()
            }
        }
    }

    func hide() {
        releaseInputCaptureForFocusLoss()
        cancelDisplayResize()
        resizeGuestDisplay = nil
        isTransitioningFullScreen = false
        machineView?.onKeyboardFocusGained = nil
        machineView?.onKeyboardFocusLost = nil
        window?.onFullScreenChanged = nil
        overlayTask?.cancel()
        overlayTask = nil
        fileDropTask?.cancel()
        clipboardActionTask?.cancel()
        machineView?.onClipboardShortcut = nil
        machineView?.onFileDragEntered = nil
        machineView?.canAcceptFileDrop = nil
        machineView?.onFileDrop = nil
        machineView?.virtualMachine = nil
        window?.delegate = nil
        window?.orderOut(nil)
        window?.close()
        window = nil
        machineView = nil
        overlayView = nil
        overlayLabel = nil
        virtualMachine = nil
        copyFromGuestAction = nil
        pasteIntoGuestAction = nil
        addSharedFolderAction = nil
        copyFilesToGuestDesktopAction = nil
        if fileDropTask == nil {
            fileDropInProgress = false
        }
        if clipboardActionTask == nil {
            clipboardActionInProgress = false
        }
        clipboardToolbarItems.removeAll()
        captureInputItem = nil
        captureInputToolbarItem = nil
        showWindowItem = nil

        let application = NSApplication.shared
        if application.delegate === self {
            application.delegate = nil
        }
        application.dockTile.badgeLabel = nil
        application.dockTile.display()
        if ownsApplicationRunLoop {
            ownsApplicationRunLoop = false
            if application.isRunning {
                application.stop(nil)
                if let wakeEvent = NSEvent.otherEvent(
                    with: .applicationDefined,
                    location: .zero,
                    modifierFlags: [],
                    timestamp: 0,
                    windowNumber: 0,
                    context: nil,
                    subtype: 0,
                    data1: 0,
                    data2: 0
                ) {
                    application.postEvent(wakeEvent, atStart: false)
                }
            }
        }
    }

    private func createWindowIfNeeded() {
        guard window == nil else { return }

        let initialSize = initialWindowSize(for: resolution)
        let container = NSView(frame: NSRect(origin: .zero, size: initialSize))

        let view = NativeVirtualMachineView(frame: container.bounds)
        NativeVMDisplayLayout.embed(view, in: container)
        view.onSwipe = { [weak self] in self?.keyboardCapture.performSwipe($0) }
        view.onKeyboardFocusGained = { [weak self] in
            // AppKit may still be updating the window's first responder.
            DispatchQueue.main.async { [weak self] in self?.updateAutomaticInputCapture() }
        }
        view.onKeyboardFocusLost = { [weak self] in self?.releaseInputCaptureForFocusLoss() }
        keyboardCapture.hasFocus = { [weak self, weak view] in
            guard let self, let view, let window = self.window else { return false }
            return NSApplication.shared.isActive && window.isKeyWindow
                && window.firstResponder === view && window.attachedSheet == nil
                && NSApplication.shared.modalWindow == nil && view.virtualMachine != nil
                && RunLoop.current.currentMode != .eventTracking
        }
        keyboardCapture.deliver = { [weak view] event in view?.deliverCapturedKey(event) }
        keyboardCapture.didStop = { [weak self] message in
            if self?.keyboardCapture.hasFocus() == false { self?.keyboardCaptureFocus.reset() }
            self?.updateInputCaptureUI()
            self?.showOverlay(message)
        }
        view.onClipboardShortcut = { [weak self] shortcut in
            guard let self else { return false }
            switch shortcut {
            case .copy:
                guard copyFromGuestAction != nil else { return false }
                // Consume repeated shortcuts while an action is running instead
                // of forwarding a second Command-C directly to the guest.
                if !clipboardActionInProgress {
                    requestCopyFromGuest()
                }
            case .paste:
                guard pasteIntoGuestAction != nil else { return false }
                if !clipboardActionInProgress {
                    requestPasteIntoGuest()
                }
            }
            return true
        }
        view.onFileDragEntered = { [weak self] in
            self?.showOverlay("Drop to copy to the VM Desktop")
        }
        view.canAcceptFileDrop = { [weak self] in
            guard let self else { return false }
            return copyFilesToGuestDesktopAction != nil && !fileDropInProgress
        }
        view.onFileDrop = { [weak self] urls in
            guard let self, copyFilesToGuestDesktopAction != nil, !fileDropInProgress else {
                return false
            }
            requestFileDrop(urls)
            return true
        }
        let overlayView = NativeDisplayOverlay()
        overlayView.translatesAutoresizingMaskIntoConstraints = false
        overlayView.material = .hudWindow
        overlayView.blendingMode = .withinWindow
        overlayView.state = .active
        overlayView.isHidden = true
        overlayView.wantsLayer = true
        overlayView.layer?.cornerRadius = 10
        overlayView.layer?.masksToBounds = true

        let overlayLabel = NSTextField(labelWithString: "")
        overlayLabel.translatesAutoresizingMaskIntoConstraints = false
        overlayLabel.alignment = .center
        overlayLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        overlayLabel.textColor = .white
        overlayLabel.isBezeled = false
        overlayLabel.isEditable = false
        overlayLabel.isSelectable = false
        overlayView.addSubview(overlayLabel)
        container.addSubview(overlayView)
        NSLayoutConstraint.activate([
            overlayView.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            overlayView.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            overlayView.widthAnchor.constraint(equalToConstant: 360),
            overlayView.heightAnchor.constraint(equalToConstant: 48),
            overlayLabel.leadingAnchor.constraint(equalTo: overlayView.leadingAnchor, constant: 16),
            overlayLabel.trailingAnchor.constraint(equalTo: overlayView.trailingAnchor, constant: -16),
            overlayLabel.centerYAnchor.constraint(equalTo: overlayView.centerYAnchor),
        ])

        let window = NativeVMDisplayWindow(
            contentRect: NSRect(origin: .zero, size: initialSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.configuredDisplaySizeInPixels = NSSize(
            width: resolution.width, height: resolution.height)
        window.onFullScreenChanged = { [weak self] in self?.fullScreenStateDidChange() }
        window.title = "Lume — \(vmName)"
        window.subtitle = "System keys remain with host"
        window.contentView = container
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.toolbarStyle = .unified
        window.toolbar = makeToolbar()
        window.center()

        self.machineView = view
        self.overlayView = overlayView
        self.overlayLabel = overlayLabel
        self.window = window
    }

    private func makeToolbar() -> NSToolbar {
        let toolbar = NSToolbar(identifier: "ai.cua.lume.native.toolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconAndLabel
        toolbar.allowsUserCustomization = false
        toolbar.autosavesConfiguration = false
        return toolbar
    }

    private func initialWindowSize(for resolution: VMDisplayResolution) -> NSSize {
        let requested = NSSize(width: resolution.width, height: resolution.height)
        guard let visibleFrame = NSScreen.main?.visibleFrame else { return requested }

        let maxWidth = max(640, visibleFrame.width * 0.9)
        let maxHeight = max(480, visibleFrame.height * 0.9)
        let scale = min(1, maxWidth / requested.width, maxHeight / requested.height)
        return NSSize(width: requested.width * scale, height: requested.height * scale)
    }

    private func attachAndShow() {
        guard let window, let machineView, let virtualMachine else { return }
        machineView.automaticallyReconfiguresDisplay = resizeGuestDisplay == nil
        machineView.virtualMachine = virtualMachine
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(machineView)
        NSApplication.shared.activate(ignoringOtherApps: true)
        scheduleDisplayResize()
    }

    private func cancelDisplayResize() {
        displayResizeTask?.cancel()
        displayResizeTask = nil
    }

    private func scheduleDisplayResize() {
        cancelDisplayResize()
        guard resizeGuestDisplay != nil, window != nil, !isTransitioningFullScreen else { return }

        // Programmatic resizes and backing-scale changes can arrive in bursts.
        // Let AppKit finish laying out the view before changing the guest mode.
        displayResizeTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(100))
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            self?.resizeDisplayToFit()
        }
    }

    private func resizeDisplayToFit() {
        displayResizeTask = nil
        guard let resizeGuestDisplay, let window, !window.inLiveResize,
            !isTransitioningFullScreen, let machineView, machineView.virtualMachine != nil
        else { return }

        window.contentView?.layoutSubtreeIfNeeded()
        let backingSize = machineView.convertToBacking(machineView.bounds).size
        let size = CGSize(width: backingSize.width.rounded(), height: backingSize.height.rounded())
        guard size.width > 0, size.height > 0 else { return }
        do {
            try resizeGuestDisplay(size)
        } catch {
            Logger.error("Could not resize native guest display", metadata: [
                "size": "\(Int(size.width))x\(Int(size.height))",
                "error": error.localizedDescription,
            ])
        }
    }

    private func installMenu(in application: NSApplication) {
        let mainMenu = NSMenu()

        let applicationItem = NSMenuItem()
        applicationItem.submenu = NSMenu(title: "Lume — \(vmName)")
        mainMenu.addItem(applicationItem)

        let fileItem = NSMenuItem()
        let fileMenu = NSMenu(title: "File")
        fileItem.submenu = fileMenu
        mainMenu.addItem(fileItem)

        let shareFolderItem = NSMenuItem(
            title: "Share Folder…",
            action: #selector(shareFolder(_:)),
            keyEquivalent: ""
        )
        shareFolderItem.target = self
        fileMenu.addItem(shareFolderItem)

        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editItem.submenu = editMenu
        mainMenu.addItem(editItem)

        let copyItem = NSMenuItem(
            title: "Copy VM → Mac",
            action: #selector(copyFromGuest(_:)),
            keyEquivalent: "c"
        )
        copyItem.toolTip = "Send Command-C to the VM, then copy the VM clipboard to this Mac"
        copyItem.target = self
        editMenu.addItem(copyItem)

        let pasteItem = NSMenuItem(
            title: "Paste Mac → VM",
            action: #selector(pasteIntoGuest(_:)),
            keyEquivalent: "v"
        )
        pasteItem.toolTip = "Copy this Mac's clipboard into the VM, then send Command-V"
        pasteItem.target = self
        editMenu.addItem(pasteItem)

        let viewItem = NSMenuItem()
        let viewMenu = NSMenu(title: "View")
        viewItem.submenu = viewMenu
        mainMenu.addItem(viewItem)
        let fullScreenItem = NSMenuItem(
            title: "Enter Full Screen",
            action: #selector(NSWindow.toggleFullScreen(_:)),
            keyEquivalent: "f"
        )
        fullScreenItem.keyEquivalentModifierMask = [.control, .command]
        viewMenu.addItem(fullScreenItem)

        let windowItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Window")
        windowItem.submenu = windowMenu
        mainMenu.addItem(windowItem)

        let showItem = NSMenuItem(
            title: "Show VM Window",
            action: #selector(showWindow(_:)),
            keyEquivalent: "0"
        )
        showItem.target = self
        windowMenu.addItem(showItem)
        showWindowItem = showItem

        windowMenu.addItem(.separator())
        let captureItem = NSMenuItem(
            title: "Capture Input",
            action: #selector(toggleInputCapture(_:)),
            keyEquivalent: "k"
        )
        captureItem.keyEquivalentModifierMask = [.command, .shift]
        captureItem.target = self
        captureItem.state = .off
        windowMenu.addItem(captureItem)
        captureInputItem = captureItem
        addCaptureOptions(to: windowMenu)

        application.mainMenu = mainMenu
        application.windowsMenu = windowMenu
    }

    @objc private func showWindow(_ sender: Any?) {
        createWindowIfNeeded()
        attachAndShow()
    }

    @objc private func copyFromGuest(_ sender: Any?) {
        requestCopyFromGuest()
    }

    @objc private func pasteIntoGuest(_ sender: Any?) {
        requestPasteIntoGuest()
    }

    @objc private func shareFolder(_ sender: Any?) {
        guard let window, let addSharedFolderAction else {
            showOverlay("Folder sharing unavailable")
            return
        }

        let panel = NSOpenPanel()
        panel.title = "Share a Folder with \(vmName)"
        panel.message = "Lume will share this folder whenever this VM starts."
        panel.prompt = "Share"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true

        let accessory = NSView(frame: NSRect(x: 0, y: 0, width: 260, height: 28))
        let readOnlyButton = NSButton(
            checkboxWithTitle: "Share as read-only",
            target: nil,
            action: nil
        )
        readOnlyButton.frame = accessory.bounds
        accessory.addSubview(readOnlyButton)
        panel.accessoryView = accessory

        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            let readOnly = readOnlyButton.state == .on
            Task { @MainActor [weak self] in
                self?.showOverlay("Sharing \(url.lastPathComponent)…")
                do {
                    try await addSharedFolderAction(url, readOnly)
                    self?.showOverlay("Shared in /Volumes/My Shared Files")
                } catch VMError.sharedFolderNotRemembered {
                    self?.showOverlay(VMError.sharedFolderNotRemembered.localizedDescription)
                } catch {
                    Logger.error(
                        "Native shared-folder action failed",
                        metadata: [
                            "vm": self?.vmName ?? "unknown",
                            "error": error.localizedDescription,
                        ])
                    self?.showOverlay("Share failed — \(error.localizedDescription)")
                }
            }
        }
    }

    private func requestFileDrop(_ urls: [URL]) {
        guard let copyFilesToGuestDesktopAction, !fileDropInProgress else {
            showOverlay("File transfer unavailable")
            return
        }

        fileDropInProgress = true
        let itemDescription = urls.count == 1 ? urls[0].lastPathComponent : "\(urls.count) items"
        showOverlay("Copying \(itemDescription) to Desktop…", automaticallyHides: false)
        let scopedURLs = urls.filter { $0.startAccessingSecurityScopedResource() }

        fileDropTask = Task { @MainActor [weak self] in
            defer {
                for url in scopedURLs {
                    url.stopAccessingSecurityScopedResource()
                }
            }
            guard let self else { return }
            defer {
                self.fileDropInProgress = false
                self.fileDropTask = nil
            }

            do {
                try await copyFilesToGuestDesktopAction(urls)
                self.showOverlay("Copied to VM Desktop")
            } catch is CancellationError {
                Logger.info(
                    "Native file drop cancelled",
                    metadata: ["vm": self.vmName, "count": "\(urls.count)"]
                )
            } catch {
                Logger.error(
                    "Native file drop failed",
                    metadata: [
                        "vm": self.vmName,
                        "count": "\(urls.count)",
                        "error": error.localizedDescription,
                    ])
                self.showOverlay("File copy failed — \(error.localizedDescription)")
            }
        }
    }

    private func requestCopyFromGuest() {
        guard let copyFromGuestAction else {
            showOverlay("Copy VM → Mac unavailable")
            return
        }
        guard beginClipboardAction() else { return }
        showOverlay("Copy VM → Mac: sending ⌘C…", automaticallyHides: false)
        clipboardActionTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.endClipboardAction()
                self.clipboardActionTask = nil
            }
            do {
                try await copyFromGuestAction()
                self.showOverlay("Copied VM clipboard to Mac")
            } catch is CancellationError {
                Logger.info("Native clipboard copy cancelled", metadata: ["vm": self.vmName])
            } catch {
                Logger.error(
                    "Native clipboard copy failed",
                    metadata: [
                        "vm": self.vmName,
                        "error": error.localizedDescription,
                    ])
                self.showOverlay("Copy VM → Mac failed — \(error.localizedDescription)")
            }
        }
    }

    private func requestPasteIntoGuest() {
        guard let pasteIntoGuestAction else {
            showOverlay("Paste Mac → VM unavailable")
            return
        }
        guard beginClipboardAction() else { return }
        showOverlay("Paste Mac → VM: syncing clipboard…", automaticallyHides: false)
        clipboardActionTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.endClipboardAction()
                self.clipboardActionTask = nil
            }
            do {
                try await pasteIntoGuestAction()
                self.showOverlay("Pasted Mac clipboard into VM")
            } catch is CancellationError {
                Logger.info("Native clipboard paste cancelled", metadata: ["vm": self.vmName])
            } catch {
                Logger.error(
                    "Native clipboard paste failed",
                    metadata: [
                        "vm": self.vmName,
                        "error": error.localizedDescription,
                    ])
                self.showOverlay("Paste Mac → VM failed — \(error.localizedDescription)")
            }
        }
    }

    private func beginClipboardAction() -> Bool {
        guard !clipboardActionInProgress else {
            showOverlay("Clipboard transfer already in progress")
            return false
        }
        clipboardActionInProgress = true
        clipboardToolbarItems.forEach { $0.isEnabled = false }
        return true
    }

    private func endClipboardAction() {
        clipboardActionInProgress = false
        clipboardToolbarItems.forEach { $0.isEnabled = true }
        window?.makeFirstResponder(machineView)
    }

    private func showOverlay(_ message: String, automaticallyHides: Bool = true) {
        guard let overlayView, let overlayLabel else { return }
        overlayTask?.cancel()
        overlayTask = nil
        overlayLabel.stringValue = message
        overlayView.alphaValue = 1
        overlayView.isHidden = false

        guard automaticallyHides else { return }
        overlayTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1.2))
            guard !Task.isCancelled, let self, let overlayView = self.overlayView else { return }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.25
                overlayView.animator().alphaValue = 0
            } completionHandler: {
                Task { @MainActor in
                    overlayView.isHidden = true
                    overlayView.alphaValue = 1
                }
            }
        }
    }

    private func addCaptureOptions(to menu: NSMenu) {
        let automatic = NSMenuItem(
            title: "Automatically Capture Input in Full Screen",
            action: #selector(toggleAutomaticCapture(_:)), keyEquivalent: "")
        automatic.target = self
        automatic.toolTip = "Start capture when entering full screen or returning to the fullscreen VM."
        menu.addItem(automatic)
        menu.addItem(.separator())
        menu.addItem(makeGestureMenuItem())
        menu.addItem(makeExclusiveMenuItem())
        updateCaptureOptions(in: menu)
    }

    private func updateCaptureOptions(in menu: NSMenu?) {
        guard let menu else { return }
        for item in menu.items where item.target === self {
            switch item.action {
            case #selector(toggleAutomaticCapture(_:)):
                item.state = automaticCaptureEnabled ? .on : .off
            case #selector(toggleAdvancedGestures(_:)):
                item.state = advancedGestures ? .on : .off
            case #selector(toggleExclusiveTrackpad(_:)):
                item.state = exclusiveEnabled ? .on : .off
            default: break
            }
        }
    }

    @objc private func toggleAutomaticCapture(_ sender: Any?) {
        automaticCaptureEnabled.toggle()
        updateCaptureOptions(in: captureInputItem?.menu)
        updateCaptureOptions(in: captureInputToolbarItem?.menu)
    }

    private func makeGestureMenuItem() -> NSMenuItem {
        let item = NSMenuItem(
            title: "Capture Advanced Trackpad Gestures",
            action: #selector(toggleAdvancedGestures(_:)), keyEquivalent: "")
        item.target = self
        item.toolTip = "Include zoom, rotation and swipes during capture. Clicks, dragging and scrolling stay enabled."
        return item
    }

    private func makeExclusiveMenuItem() -> NSMenuItem {
        let item = NSMenuItem(
            title: "Exclusive Trackpad Mode",
            action: #selector(toggleExclusiveTrackpad(_:)), keyEquivalent: "")
        item.target = self
        item.toolTip = "Temporarily disable host swipes, multi-finger pinch and three-finger drag while capturing."
        item.isHidden = !isMacOSGuest
        return item
    }

    @objc private func toggleExclusiveTrackpad(_ sender: Any?) {
        exclusiveEnabled.toggle()
        if exclusiveEnabled && !advancedGestures {
            advancedGestures = true
        }
        updateInputCaptureUI()
    }

    @objc private func toggleAdvancedGestures(_ sender: Any?) {
        advancedGestures.toggle()
        if !advancedGestures && exclusiveEnabled {
            exclusiveEnabled = false
        }
        updateInputCaptureUI()
    }

    @objc private func toggleInputCapture(_ sender: Any?) {
        if keyboardCapture.isActive {
            releaseInputCapture()
            showOverlay("Input capture disabled")
            return
        }
        guard let machineView, machineView.virtualMachine != nil,
            window?.makeFirstResponder(machineView) == true else { return }
        do {
            try keyboardCapture.start()
            updateInputCaptureUI()
            showOverlay("Input capture enabled — ⇧⌘K to release")
        } catch {
            updateInputCaptureUI()
            let alert = NSAlert()
            alert.messageText = "Input capture unavailable"
            alert.informativeText = error.localizedDescription
            if let window { alert.beginSheetModal(for: window) }
        }
    }

    private func releaseInputCapture() {
        keyboardCapture.stop()
        updateInputCaptureUI()
    }

    private func releaseInputCaptureForFocusLoss() {
        keyboardCaptureFocus.reset()
        releaseInputCapture()
    }

    private func updateAutomaticInputCapture() {
        // Another viewer may have changed the shared settings.
        updateInputCaptureUI()
        guard keyboardCaptureFocus.update(
            isFullScreen: window?.isDisplayFullScreen == true,
            hasFocus: keyboardCapture.hasFocus(),
            automaticCaptureEnabled: automaticCaptureEnabled), !keyboardCapture.isActive
        else { return }
        do {
            try keyboardCapture.start(promptForAccessibility: false)
            updateInputCaptureUI()
            showOverlay("Input capture enabled — ⇧⌘K to release")
        } catch {
            updateInputCaptureUI()
            if case NativeKeyboardCapture.CaptureError.accessibilityRequired = error {
                showOverlay("Capture Input needs Accessibility access")
            } else {
                showOverlay("Input capture unavailable — use Capture Input")
            }
        }
    }

    private func fullScreenStateDidChange() {
        isTransitioningFullScreen = false
        scheduleDisplayResize()
        if window?.isDisplayFullScreen == true {
            updateAutomaticInputCapture()
        } else {
            releaseInputCaptureForFocusLoss()
        }
    }

    private func updateInputCaptureUI() {
        let captured = keyboardCapture.isActive
        machineView?.configureInputCapture(
            active: captured, advancedGestures: advancedGestures, isMacOSGuest: isMacOSGuest)
        let label = captured ? "Release Input" : "Capture Input"
        captureInputItem?.title = label
        captureInputToolbarItem?.label = label
        captureInputToolbarItem?.toolTip = captured
            ? "Release input (⇧⌘K)"
            : "Capture keyboard and trackpad input (⇧⌘K, requires Accessibility access)"
        updateCaptureOptions(in: captureInputItem?.menu)
        updateCaptureOptions(in: captureInputToolbarItem?.menu)
        exclusiveTrackpad.setEnabled(captured && advancedGestures && exclusiveEnabled && isMacOSGuest)
        updateCaptureSubtitle()
    }

    private func updateCaptureSubtitle() {
        let mode: String
        switch exclusiveTrackpad.state {
        case .starting: mode = "Starting exclusive capture"
        case .active: mode = "Exclusive trackpad"
        case .restoreFailed: mode = "Check host gestures"
        case .unavailable, .off: mode = advancedGestures ? "Input captured" : "Basic input captured"
        }
        window?.subtitle = keyboardCapture.isActive
            ? "\(mode) — ⇧⌘K to release" : "System keys remain with host"
    }

    func windowDidBecomeKey(_ notification: Notification) { updateAutomaticInputCapture() }
    func applicationDidBecomeActive(_ notification: Notification) { updateAutomaticInputCapture() }
    func windowDidResize(_ notification: Notification) {
        if window?.inLiveResize == false { scheduleDisplayResize() }
    }
    func windowWillStartLiveResize(_ notification: Notification) { cancelDisplayResize() }
    func windowDidEndLiveResize(_ notification: Notification) { scheduleDisplayResize() }
    func windowDidChangeBackingProperties(_ notification: Notification) { scheduleDisplayResize() }
    func windowWillEnterFullScreen(_ notification: Notification) { beginFullScreenTransition() }
    func windowWillExitFullScreen(_ notification: Notification) { beginFullScreenTransition() }
    func windowDidEnterFullScreen(_ notification: Notification) { fullScreenStateDidChange() }
    func windowDidExitFullScreen(_ notification: Notification) { fullScreenStateDidChange() }
    func windowDidFailToEnterFullScreen(_ window: NSWindow) { fullScreenStateDidChange() }
    func windowDidFailToExitFullScreen(_ window: NSWindow) { fullScreenStateDidChange() }
    func windowDidResignKey(_ notification: Notification) { releaseInputCaptureForFocusLoss() }
    func windowWillBeginSheet(_ notification: Notification) { releaseInputCaptureForFocusLoss() }
    func applicationDidResignActive(_ notification: Notification) { releaseInputCaptureForFocusLoss() }

    private func beginFullScreenTransition() {
        isTransitioningFullScreen = true
        cancelDisplayResize()
    }

    func windowDidEndSheet(_ notification: Notification) {
        DispatchQueue.main.async { [weak self] in self?.updateAutomaticInputCapture() }
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.lumeCopy, .lumePaste, .lumeShareFolder, .flexibleSpace, .lumeCaptureInput]
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.lumeCopy, .lumePaste, .lumeShareFolder, .flexibleSpace, .lumeCaptureInput]
    }

    func toolbar(
        _ toolbar: NSToolbar,
        itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        if itemIdentifier == .lumeCaptureInput {
            let item = NSMenuToolbarItem(itemIdentifier: itemIdentifier)
            item.menu = NSMenu()
            addCaptureOptions(to: item.menu)
            item.label = "Capture Input"
            item.paletteLabel = "Capture Input"
            item.toolTip = "Capture keyboard and trackpad input (⇧⌘K, requires Accessibility access)"
            item.image = NSImage(systemSymbolName: "keyboard", accessibilityDescription: "Capture Input")
            item.target = self
            item.action = #selector(toggleInputCapture(_:))
            captureInputToolbarItem = item
            return item
        }

        let item = NSToolbarItem(itemIdentifier: itemIdentifier)
        switch itemIdentifier {
        case .lumeCopy:
            item.label = "Copy VM → Mac"
            item.paletteLabel = "Copy VM to Mac"
            item.toolTip = "Send Command-C to the VM, then copy the VM clipboard to this Mac"
            item.image = NSImage(
                systemSymbolName: "arrow.left.doc.on.clipboard",
                accessibilityDescription: "Copy VM clipboard to Mac"
            ) ?? NSImage(systemSymbolName: "arrow.left", accessibilityDescription: "VM to Mac")
            item.target = self
            item.action = #selector(copyFromGuest(_:))
            clipboardToolbarItems.append(item)
        case .lumePaste:
            item.label = "Paste Mac → VM"
            item.paletteLabel = "Paste Mac into VM"
            item.toolTip = "Copy this Mac's clipboard into the VM, then send Command-V"
            item.image = NSImage(
                systemSymbolName: "arrow.right.doc.on.clipboard",
                accessibilityDescription: "Paste Mac clipboard into VM"
            ) ?? NSImage(systemSymbolName: "arrow.right", accessibilityDescription: "Mac to VM")
            item.target = self
            item.action = #selector(pasteIntoGuest(_:))
            clipboardToolbarItems.append(item)
        case .lumeShareFolder:
            item.label = "Share Folder"
            item.paletteLabel = "Share Folder"
            item.toolTip = "Expose a host folder to the running VM with VirtioFS"
            item.image = NSImage(
                systemSymbolName: "folder.badge.plus",
                accessibilityDescription: "Share Folder"
            )
            item.target = self
            item.action = #selector(shareFolder(_:))
        default:
            return nil
        }
        return item
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        releaseInputCaptureForFocusLoss()
        cancelDisplayResize()
        machineView?.virtualMachine = nil
        sender.orderOut(nil)
        return false
    }

    func window(
        _ window: NSWindow,
        willUseFullScreenPresentationOptions proposedOptions: NSApplication.PresentationOptions
    ) -> NSApplication.PresentationOptions {
        var options = proposedOptions
        options.remove([.hideMenuBar, .hideDock])
        options.formUnion([.fullScreen, .autoHideMenuBar, .autoHideDock, .autoHideToolbar])
        return options
    }

    func applicationShouldHandleReopen(
        _ sender: NSApplication,
        hasVisibleWindows flag: Bool
    ) -> Bool {
        if !flag {
            createWindowIfNeeded()
            attachAndShow()
        }
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        releaseInputCaptureForFocusLoss()
        cancelDisplayResize()
        // The guest lifecycle remains authoritative. A Dock Quit request hides the viewer.
        machineView?.virtualMachine = nil
        window?.orderOut(nil)
        return .terminateCancel
    }
}

@MainActor
func defaultDisplayPresenter(mode: DisplayMode, vncService: VNCService) -> VMDisplayPresenter {
    switch mode {
    case .vnc:
        return VNCClientPresenter(vncService: vncService)
    case .native:
        return NativeVMDisplayPresenter()
    case .none:
        return NoDisplayPresenter()
    }
}
