import AppKit
import Testing
import Virtualization

@testable import lume

@MainActor
@Test("Native VM display fills its content area when growing and shrinking")
func nativeVMDisplayFillsResizedContent() {
    let container = NSView(frame: NSRect(x: 0, y: 0, width: 1024, height: 768))
    let view = VZVirtualMachineView(frame: container.bounds)
    NativeVMDisplayLayout.embed(view, in: container)

    for size in [
        NSSize(width: 1728, height: 1117), NSSize(width: 900, height: 600),
        NSSize(width: 1200, height: 900),
    ] {
        container.setFrameSize(size)
        container.layoutSubtreeIfNeeded()
        #expect(view.frame == container.bounds)
    }
    #expect(view.automaticallyReconfiguresDisplay)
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
