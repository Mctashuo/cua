import AppKit

/// AppKit's Space-based fullscreen reserves a black strip around the camera
/// housing. A borderless window can use the entire screen, including that strip.
@MainActor
struct NativeVMFullscreenLayout {
    static func usesEntireDisplay(
        configuredSizeInPixels: NSSize?, screenSizeInPixels: NSSize
    ) -> Bool {
        guard let configuredSizeInPixels else { return false }
        return configuredSizeInPixels == screenSizeInPixels
    }

    let frame: NSRect
    let styleMask: NSWindow.StyleMask
    let toolbar: NSToolbar?
    let toolbarIsVisible: Bool?
    let isMovable: Bool
    let hasShadow: Bool

    init(window: NSWindow) {
        frame = window.frame
        styleMask = window.styleMask
        toolbar = window.toolbar
        toolbarIsVisible = window.toolbar?.isVisible
        isMovable = window.isMovable
        hasShadow = window.hasShadow
    }

    func enter(window: NSWindow, screenFrame: NSRect) {
        window.toolbar?.isVisible = false
        window.styleMask = .borderless
        window.isMovable = false
        window.hasShadow = false
        window.setFrame(screenFrame, display: true)
    }

    func restore(window: NSWindow) {
        window.styleMask = styleMask
        // Removing the titled style detaches the toolbar from NSWindow.
        window.toolbar = toolbar
        if let toolbarIsVisible { window.toolbar?.isVisible = toolbarIsVisible }
        window.isMovable = isMovable
        window.hasShadow = hasShadow
        window.setFrame(frame, display: true)
    }

    static func presentationOptions(
        preserving options: NSApplication.PresentationOptions
    ) -> NSApplication.PresentationOptions {
        var options = options
        // autoHideToolbar is valid only for AppKit's Space-based fullscreen.
        options.remove([.fullScreen, .autoHideToolbar, .hideMenuBar, .hideDock])
        options.formUnion([.autoHideMenuBar, .autoHideDock])
        return options
    }
}

@MainActor
final class NativeVMDisplayWindow: NSWindow {
    // Use the saved VM resolution, not the view size that changes while resizing.
    var configuredDisplaySizeInPixels: NSSize?
    var onFullScreenChanged: (() -> Void)?
    private var windowedLayout: NativeVMFullscreenLayout?
    private var windowedPresentationOptions: NSApplication.PresentationOptions?

    var isDisplayFullScreen: Bool {
        windowedLayout != nil || styleMask.contains(.fullScreen)
    }

    // Borderless windows must explicitly remain eligible for keyboard focus.
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func toggleFullScreen(_ sender: Any?) {
        let responder = firstResponder
        if windowedLayout != nil {
            exitDisplayFullScreen()
        } else if !styleMask.contains(.fullScreen), let screen,
            NativeVMFullscreenLayout.usesEntireDisplay(
                configuredSizeInPixels: configuredDisplaySizeInPixels,
                screenSizeInPixels: screen.convertRectToBacking(screen.frame).size)
        {
            let application = NSApplication.shared
            let layout = NativeVMFullscreenLayout(window: self)
            windowedLayout = layout
            windowedPresentationOptions = application.presentationOptions
            application.presentationOptions = NativeVMFullscreenLayout.presentationOptions(
                preserving: application.presentationOptions)
            layout.enter(window: self, screenFrame: screen.frame)
            NotificationCenter.default.addObserver(
                self, selector: #selector(updateFullScreenFrame),
                name: NSApplication.didChangeScreenParametersNotification, object: nil)
            NotificationCenter.default.addObserver(
                self, selector: #selector(updateFullScreenFrame),
                name: NSWindow.didChangeScreenNotification, object: self)
        } else {
            // AppKit creates a fullscreen Space and handles its native exit.
            super.toggleFullScreen(sender)
            return
        }
        makeFirstResponder(responder)
        if windowedLayout != nil { onFullScreenChanged?() }
    }

    func exitDisplayFullScreen() {
        guard let layout = windowedLayout else { return }
        windowedLayout = nil
        NotificationCenter.default.removeObserver(
            self, name: NSApplication.didChangeScreenParametersNotification, object: nil)
        NotificationCenter.default.removeObserver(
            self, name: NSWindow.didChangeScreenNotification, object: self)
        layout.restore(window: self)
        if let windowedPresentationOptions {
            NSApplication.shared.presentationOptions = windowedPresentationOptions
        }
        windowedPresentationOptions = nil
        onFullScreenChanged?()
    }

    @objc private func updateFullScreenFrame(_ notification: Notification) {
        guard isDisplayFullScreen, let screen, frame != screen.frame else { return }
        setFrame(screen.frame, display: true)
    }

    override func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(toggleFullScreen(_:)) {
            menuItem.title = isDisplayFullScreen ? "Exit Full Screen" : "Enter Full Screen"
            return true
        }
        return super.validateMenuItem(menuItem)
    }

    override func orderOut(_ sender: Any?) {
        exitDisplayFullScreen()
        super.orderOut(sender)
    }

    override func close() {
        exitDisplayFullScreen()
        super.close()
    }
}
