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

    for size in [NSSize(width: 1728, height: 1117), NSSize(width: 900, height: 600),
                 NSSize(width: 1200, height: 900)] {
        container.setFrameSize(size)
        container.layoutSubtreeIfNeeded()
        #expect(view.frame == container.bounds)
    }
    #expect(view.automaticallyReconfiguresDisplay)
}

@MainActor
@Test("Native fullscreen auto-hides host controls with valid presentation options")
func nativeVMFullScreenPresentation() {
    let presenter = NativeVMDisplayPresenter()
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
        styleMask: [.titled, .resizable], backing: .buffered, defer: true
    )
    window.isReleasedWhenClosed = false
    defer { window.close() }

    let options = presenter.window(
        window, willUseFullScreenPresentationOptions: [.fullScreen, .hideDock, .hideMenuBar]
    )
    #expect(options.contains([.fullScreen, .autoHideToolbar, .autoHideMenuBar, .autoHideDock]))
    #expect(!options.contains(.hideMenuBar))
    #expect(!options.contains(.hideDock))
}
