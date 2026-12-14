import AppKit
import Testing
import Virtualization

@testable import lume

@MainActor
@Test("Only a saved resolution matching the selected display uses borderless fullscreen")
func nativeVMFullScreenModeSelection() {
    let retinaDisplay = NSSize(width: 3456, height: 2234)
    let externalDisplay = NSSize(width: 3840, height: 2160)
    let scaledDisplay = NSSize(width: 5120, height: 2880)
    for (configuredSize, screenSize, expected) in [
        (Optional(retinaDisplay), retinaDisplay, true),
        (NSSize(width: 3456, height: 2168), retinaDisplay, false),
        (NSSize(width: 1728, height: 1117), retinaDisplay, false),
        (externalDisplay, externalDisplay, true),
        (retinaDisplay, externalDisplay, false),
        (scaledDisplay, scaledDisplay, true),
        (nil, retinaDisplay, false),
    ] {
        #expect(
            NativeVMFullscreenLayout.usesEntireDisplay(
                configuredSizeInPixels: configuredSize, screenSizeInPixels: screenSize) == expected)
    }
}

@MainActor
@Test("Native fullscreen Spaces auto-hide the host toolbar and use valid presentation options")
func nativeVMFullScreenSpacePresentation() {
    let presenter = NativeVMDisplayPresenter()
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
        styleMask: [.titled, .resizable], backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let options = presenter.window(
        window, willUseFullScreenPresentationOptions: [.fullScreen, .hideDock, .hideMenuBar])
    #expect(options.contains([.fullScreen, .autoHideToolbar, .autoHideMenuBar, .autoHideDock]))
    #expect(!options.contains(.hideMenuBar))
    #expect(!options.contains(.hideDock))
}

@MainActor
private final class FullscreenShortcutWindow: NSWindow {
    var toggleCount = 0
    override func toggleFullScreen(_ sender: Any?) { toggleCount += 1 }
}

@MainActor
@Test("The VM view reserves Control-Command-F for its host window and consumes repeats")
func nativeVMFullScreenShortcut() throws {
    let window = FullscreenShortcutWindow(
        contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
        styleMask: [.titled], backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let view = NativeVirtualMachineView(frame: window.contentView!.bounds)
    window.contentView = view
    let event = try #require(
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.control, .command],
            timestamp: 1, windowNumber: window.windowNumber, context: nil,
            characters: "f", charactersIgnoringModifiers: "f", isARepeat: false, keyCode: 3))
    let repeated = try #require(
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.control, .command],
            timestamp: 2, windowNumber: window.windowNumber, context: nil,
            characters: "f", charactersIgnoringModifiers: "f", isARepeat: true, keyCode: 3))

    #expect(view.performKeyEquivalent(with: event))
    #expect(window.toggleCount == 1)
    #expect(view.performKeyEquivalent(with: repeated))
    view.keyDown(with: repeated)
    #expect(window.toggleCount == 1)
    view.keyDown(with: event)
    #expect(window.toggleCount == 2)
}

@MainActor
@Test("Other guest keys and modifier combinations do not toggle host fullscreen")
func nativeVMFullScreenShortcutDoesNotStealGuestKeys() throws {
    let window = FullscreenShortcutWindow(
        contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
        styleMask: [.titled], backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let view = NativeVirtualMachineView(frame: window.contentView!.bounds)
    window.contentView = view
    for flags: NSEvent.ModifierFlags in [
        [], .command, .control, [.command, .control, .shift],
        [.command, .control, .option],
    ] {
        let event = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: 1, windowNumber: window.windowNumber, context: nil,
                characters: "f", charactersIgnoringModifiers: "f", isARepeat: false, keyCode: 3))
        _ = view.performKeyEquivalent(with: event)
        view.keyDown(with: event)
        #expect(window.toggleCount == 0)
    }
    let otherKey = try #require(
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.command, .control],
            timestamp: 1, windowNumber: window.windowNumber, context: nil,
            characters: "h", charactersIgnoringModifiers: "h", isARepeat: false, keyCode: 4))
    _ = view.performKeyEquivalent(with: otherKey)
    view.keyDown(with: otherKey)
    #expect(window.toggleCount == 0)
}

@MainActor
@Test("Native VM display fills its content area without changing its resize policy", arguments: [false, true])
func nativeVMDisplayFillsResizedContent(automaticallyReconfiguresDisplay: Bool) {
    let container = NSView(frame: NSRect(x: 0, y: 0, width: 1024, height: 768))
    let view = VZVirtualMachineView(frame: container.bounds)
    view.automaticallyReconfiguresDisplay = automaticallyReconfiguresDisplay
    NativeVMDisplayLayout.embed(view, in: container)

    for size in [
        NSSize(width: 1728, height: 1117), NSSize(width: 900, height: 600),
        NSSize(width: 1200, height: 900),
    ] {
        container.setFrameSize(size)
        container.layoutSubtreeIfNeeded()
        #expect(view.frame == container.bounds)
    }
    #expect(view.automaticallyReconfiguresDisplay == automaticallyReconfiguresDisplay)
}

@MainActor
@Test("Borderless fullscreen auto-hides host controls with valid presentation options")
func nativeVMFullScreenPresentation() {
    let options = NativeVMFullscreenLayout.presentationOptions(
        preserving: [.fullScreen, .autoHideToolbar, .hideDock, .hideMenuBar, .disableAppleMenu])
    #expect(options.contains([.autoHideMenuBar, .autoHideDock, .disableAppleMenu]))
    #expect(!options.contains(.fullScreen))
    #expect(!options.contains(.autoHideToolbar))
    #expect(!options.contains(.hideMenuBar))
    #expect(!options.contains(.hideDock))
}

@MainActor
@Test(
    "Fullscreen covers the menu bar strip and restores window geometry and controls",
    arguments: [
        NSRect(x: 0, y: 0, width: 1728, height: 1117),
        NSRect(x: -85, y: 1117, width: 1920, height: 1080),
    ])
func nativeVMFullScreenLayout(screenFrame: NSRect) {
    let window = NativeVMDisplayWindow(
        contentRect: NSRect(x: 100, y: 100, width: 800, height: 600),
        styleMask: [.titled, .closable, .miniaturizable, .resizable],
        backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let toolbar = NSToolbar(identifier: "fullscreen-layout-test")
    window.toolbar = toolbar
    let container = NSView(frame: window.contentView!.bounds)
    window.contentView = container
    let view = VZVirtualMachineView(frame: container.bounds)
    NativeVMDisplayLayout.embed(view, in: container)
    let layout = NativeVMFullscreenLayout(window: window)

    for _ in 0..<2 {
        layout.enter(window: window, screenFrame: screenFrame)
        container.layoutSubtreeIfNeeded()
        #expect(window.frame == screenFrame)
        #expect(window.convertToScreen(container.convert(view.bounds, from: view)) == screenFrame)
        #expect(window.styleMask == .borderless)
        #expect(!toolbar.isVisible)
        #expect(!window.isMovable)
        #expect(window.canBecomeKey && window.canBecomeMain)

        layout.restore(window: window)
        #expect(window.frame == layout.frame)
        #expect(window.styleMask == layout.styleMask)
        #expect(toolbar.isVisible == layout.toolbarIsVisible)
        #expect(window.isMovable == layout.isMovable)
        #expect(window.hasShadow == layout.hasShadow)
        #expect(window.toolbar === toolbar)
        #expect(window.contentView === container)
    }
}
