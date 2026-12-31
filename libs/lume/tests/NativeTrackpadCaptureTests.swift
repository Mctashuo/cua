import AppKit
import IOKit.hidsystem
import Testing

@testable import lume

private func fingers(_ count: Int, dx: CGFloat = 0, dy: CGFloat = 0) -> NativeTrackpadSwipe.Positions {
    var points: NativeTrackpadSwipe.Positions = [:]
    for index in 0..<count {
        points[NSNumber(value: index)] = CGPoint(x: 0.3 + CGFloat(index) * 0.1 + dx, y: 0.5 + dy)
    }
    return points
}

@MainActor
@Test("A completed swipe sends one balanced Control-arrow chord to the guest")
func trackpadCaptureSwipes() throws {
    for (dx, dy, key): (CGFloat, CGFloat, UInt16) in [
        (-0.2, 0, 124), (0.2, 0, 123), (0, 0.2, 126), (0, -0.2, 125),
    ] {
        var swipe = NativeTrackpadSwipe()
        swipe.begin(fingers(3))
        swipe.begin(fingers(4))
        let result = swipe.end(fingers(4, dx: dx, dy: dy), remaining: 3)
        let action = try #require(result)
        #expect(swipe.end(fingers(3, dx: dx, dy: dy), remaining: 0) == nil)
        var sent: [NSEvent] = []
        let session = NativeKeyboardCaptureSession { sent.append($0) }
        session.performSwipe(action)
        session.stop()
        session.performSwipe(action)
        #expect(sent.map(\.type) == [.flagsChanged, .keyDown, .keyUp, .flagsChanged])
        #expect(sent.map(\.keyCode) == [59, key, key, 59])
        #expect(sent.prefix(3).allSatisfy {
            $0.modifierFlags.contains(.control)
                && $0.modifierFlags.rawValue & UInt(NX_DEVICELCTLKEYMASK) != 0
        })
        #expect(sent.last?.modifierFlags.isEmpty == true)
    }
}

@Test("Scrolling, small motions, turns and cancelled drags do not trigger shortcuts")
func trackpadCaptureRejectsOtherGestures() {
    var swipe = NativeTrackpadSwipe()
    for count in [1, 2, 5] {
        swipe.begin(fingers(count))
        #expect(swipe.end(fingers(count, dx: 0.25), remaining: 0) == nil)
    }
    swipe.begin(fingers(3))
    #expect(swipe.end(fingers(3, dx: 0.05), remaining: 0) == nil)
    swipe.begin(fingers(3))
    var pinch = fingers(3, dx: 0.2)
    pinch[NSNumber(value: 0)] = CGPoint(x: 0.05, y: 0.5)
    #expect(swipe.end(pinch, remaining: 0) == nil)
    swipe.begin(fingers(3))
    swipe.cancel()
    swipe.begin(fingers(4))
    #expect(swipe.end(fingers(4, dy: 0.2), remaining: 0) == nil)
    swipe.begin(fingers(3))
    #expect(swipe.end(fingers(3, dy: 0.2), remaining: 0) == .missionControl)
}

@MainActor
@Test("Changing gesture capture clears pending swipes without releasing the keyboard")
func nativeInputGestureToggle() {
    let view = NativeVirtualMachineView(frame: .zero)
    view.configureInputCapture(active: true, advancedGestures: true, isMacOSGuest: true)
    #expect(view.allowedTouchTypes.contains(.indirect))
    #expect(view.forwardsAdvancedGestures)
    view.swipeTracker.begin(fingers(3))
    view.configureInputCapture(active: true, advancedGestures: false, isMacOSGuest: true)
    #expect(view.capturesSystemKeys)
    #expect(!view.allowedTouchTypes.contains(.indirect))
    #expect(!view.forwardsAdvancedGestures)
    #expect(view.swipeTracker.end(fingers(3, dy: 0.3), remaining: 0) == nil)
    view.configureInputCapture(active: false, advancedGestures: false, isMacOSGuest: true)
    #expect(!view.capturesSystemKeys)
    #expect(view.forwardsAdvancedGestures)
    view.configureInputCapture(active: true, advancedGestures: true, isMacOSGuest: false)
    #expect(!view.captureSwipes)
}

@MainActor
@Test("Fullscreen capture and trackpad options persist independently across viewers")
func nativeInputToolbarPreference() throws {
    let suite = "lume.tests.input.\(UUID().uuidString)"
    let preferences = try #require(UserDefaults(suiteName: suite))
    defer { preferences.removePersistentDomain(forName: suite) }

    func options(_ presenter: NativeVMDisplayPresenter) throws -> NSMenu {
        let toolbar = NSToolbar(identifier: "test")
        let items = presenter.toolbarDefaultItemIdentifiers(toolbar).compactMap {
            presenter.toolbar(toolbar, itemForItemIdentifier: $0, willBeInsertedIntoToolbar: true)
                as? NSMenuToolbarItem
        }
        let button = try #require(items.first)
        #expect(button.action != nil)
        return button.menu
    }

    let presenter = NativeVMDisplayPresenter(preferences: preferences)
    let menu = try options(presenter)
    let automaticTitle = "Automatically Capture Input in Full Screen"
    let advancedTitle = "Capture Advanced Trackpad Gestures"
    let exclusiveTitle = "Exclusive Trackpad Mode"
    let automatic = try #require(menu.item(withTitle: automaticTitle))
    let item = try #require(menu.item(withTitle: advancedTitle))
    let exclusive = try #require(menu.item(withTitle: exclusiveTitle))
    #expect(automatic.state == .on)
    let toggleAutomatic = try #require(automatic.action)
    #expect(NSApplication.shared.sendAction(toggleAutomatic, to: automatic.target, from: automatic))
    #expect(automatic.state == .off)
    #expect(exclusive.state == .off)
    #expect(item.state == .on)
    let toggle = try #require(item.action)
    #expect(NSApplication.shared.sendAction(toggle, to: item.target, from: item))
    #expect(item.state == .off)
    let reopened = NativeVMDisplayPresenter(preferences: preferences)
    let restored = try options(reopened)
    #expect(restored.item(withTitle: automaticTitle)?.state == .off)
    #expect(restored.item(withTitle: advancedTitle)?.state == .off)
    let optIn = try #require(exclusive.action)
    #expect(NSApplication.shared.sendAction(optIn, to: exclusive.target, from: exclusive))
    #expect(item.state == .on)
    #expect(exclusive.state == .on)
    let next = NativeVMDisplayPresenter(preferences: preferences)
    let nextMenu = try options(next)
    #expect(nextMenu.item(withTitle: exclusiveTitle)?.state == .on)
    #expect(nextMenu.item(withTitle: automaticTitle)?.state == .off)
    #expect(NSApplication.shared.sendAction(toggle, to: item.target, from: item))
    #expect(exclusive.state == .off)
    // A viewer that was already open follows once it gets the focus.
    #expect(NSApplication.shared.sendAction(toggleAutomatic, to: automatic.target, from: automatic))
    next.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification))
    #expect(nextMenu.item(withTitle: automaticTitle)?.state == .on)
    #expect(nextMenu.item(withTitle: advancedTitle)?.state == .off)
    #expect(nextMenu.item(withTitle: exclusiveTitle)?.state == .off)
    // Also when its window stayed key while another app was in front.
    #expect(NSApplication.shared.sendAction(toggleAutomatic, to: automatic.target, from: automatic))
    #expect(NSApplication.shared.sendAction(optIn, to: exclusive.target, from: exclusive))
    next.applicationDidBecomeActive(
        Notification(name: NSApplication.didBecomeActiveNotification))
    #expect(nextMenu.item(withTitle: automaticTitle)?.state == .off)
    #expect(nextMenu.item(withTitle: advancedTitle)?.state == .on)
    #expect(nextMenu.item(withTitle: exclusiveTitle)?.state == .on)
}
