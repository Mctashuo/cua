import AppKit
@preconcurrency import ApplicationServices
import IOKit.hidsystem

/// Capture once per focused fullscreen visit. Duplicate AppKit notifications
/// must not undo the user's release shortcut or retry an interrupted event tap.
struct NativeKeyboardCaptureFocus {
    var automaticCaptureEnabled = true
    private var wasFocusedFullScreen = false

    mutating func update(isFullScreen: Bool, hasFocus: Bool) -> Bool {
        let isFocusedFullScreen = isFullScreen && hasFocus
        // Track visits even when disabled. Enabling the preference mid-visit
        // must not let a duplicate focus notification start capture.
        defer { wasFocusedFullScreen = isFocusedFullScreen }
        return automaticCaptureEnabled && isFocusedFullScreen && !wasFocusedFullScreen
    }

    mutating func reset() {
        wasFocusedFullScreen = false
    }
}

/// A capture session owns only events delivered to its guest. It never posts input
/// back into the host event stream (which would trigger global shortcuts again).
@MainActor
final class NativeKeyboardCaptureSession {
    enum Disposition { case passThrough, consumed, release }

    private(set) var isActive = true
    private var pressedKeys: [UInt16: NSEvent] = [:]
    private var modifiers: NSEvent.ModifierFlags = []
    private var initializedModifiers = false
    private let deliver: (NSEvent) -> Void

    init(deliver: @escaping (NSEvent) -> Void) {
        self.deliver = deliver
    }

    static func isReleaseShortcut(_ event: NSEvent) -> Bool {
        event.type == .keyDown && event.keyCode == 40
            && event.modifierFlags.intersection([.command, .shift, .option, .control])
                == [.command, .shift]
    }

    func handle(_ event: NSEvent) -> Disposition {
        guard isActive else { return .passThrough }
        guard [.keyDown, .keyUp, .flagsChanged].contains(event.type) else {
            return .passThrough
        }
        if Self.isReleaseShortcut(event) {
            stop()
            return .release
        }
        // Capture may be enabled with Command/Shift already held. Virtualization
        // needs the sided modifier transitions, not just flags on a keyDown.
        if !initializedModifiers {
            initializedModifiers = true
            var initialFlags = event.modifierFlags
            for modifier in Self.modifierKeys {
                initialFlags.remove(modifier.flags)
            }
            for modifier in Self.modifierKeys
            where event.modifierFlags.rawValue & modifier.deviceMask != 0 {
                if event.type == .flagsChanged && event.keyCode == modifier.code { continue }
                initialFlags.formUnion(modifier.flags)
                send(type: .flagsChanged, code: modifier.code, flags: initialFlags)
            }
        }
        modifiers = event.modifierFlags
        switch event.type {
        case .keyDown: pressedKeys[event.keyCode] = event
        case .keyUp: pressedKeys.removeValue(forKey: event.keyCode)
        default: break
        }
        deliver(event)
        return .consumed
    }

    // Deliver only to Virtualization. Never post a shortcut to the host or
    // disturb a real chord (including a physically held Control key).
    func performSwipe(_ action: NativeTrackpadSwipe.Action) {
        guard isActive, pressedKeys.isEmpty,
            modifiers.intersection([.control, .command, .shift, .option]).isEmpty
        else { return }
        let control = NSEvent.ModifierFlags.control.union(
            NSEvent.ModifierFlags(rawValue: UInt(NX_DEVICELCTLKEYMASK)))
        let flags = control.union([.numericPad, .function])
        let character: String
        switch action {
        case .previousSpace: character = "\u{f702}"
        case .nextSpace: character = "\u{f703}"
        case .appWindows: character = "\u{f701}"
        case .missionControl: character = "\u{f700}"
        }
        send(type: .flagsChanged, code: 59, flags: control)
        send(type: .keyDown, code: action.rawValue, flags: flags,
             characters: character, unmodifiedCharacters: character)
        send(type: .keyUp, code: action.rawValue, flags: flags,
             characters: character, unmodifiedCharacters: character)
        send(type: .flagsChanged, code: 59, flags: [])
    }

    func stop() {
        guard isActive else { return }
        isActive = false
        for code in pressedKeys.keys.sorted() {
            let original = pressedKeys[code]!
            send(
                type: .keyUp, code: code, flags: modifiers,
                characters: original.characters ?? "",
                unmodifiedCharacters: original.charactersIgnoringModifiers ?? "")
        }
        pressedKeys.removeAll()
        for modifier in Self.modifierKeys where modifiers.rawValue & modifier.deviceMask != 0 {
            modifiers.remove(NSEvent.ModifierFlags(rawValue: modifier.deviceMask))
            if !Self.modifierKeys.contains(where: {
                $0.aggregate == modifier.aggregate && modifiers.rawValue & $0.deviceMask != 0
            }) {
                modifiers.remove(modifier.aggregate)
            }
            send(type: .flagsChanged, code: modifier.code, flags: modifiers)
        }
        modifiers = []
    }

    private func send(
        type: NSEvent.EventType, code: UInt16, flags: NSEvent.ModifierFlags,
        characters: String = "", unmodifiedCharacters: String = ""
    ) {
        if let event = NSEvent.keyEvent(
            with: type, location: .zero, modifierFlags: flags,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0,
            context: nil, characters: characters,
            charactersIgnoringModifiers: unmodifiedCharacters, isARepeat: false, keyCode: code
        ) {
            deliver(event)
        }
    }

    private struct ModifierKey {
        let code: UInt16
        let deviceMask: UInt
        let aggregate: NSEvent.ModifierFlags
        var flags: NSEvent.ModifierFlags {
            aggregate.union(NSEvent.ModifierFlags(rawValue: deviceMask))
        }
    }

    private static let modifierKeys: [ModifierKey] = [
        .init(code: 55, deviceMask: UInt(NX_DEVICELCMDKEYMASK), aggregate: .command),
        .init(code: 54, deviceMask: UInt(NX_DEVICERCMDKEYMASK), aggregate: .command),
        .init(code: 56, deviceMask: UInt(NX_DEVICELSHIFTKEYMASK), aggregate: .shift),
        .init(code: 60, deviceMask: UInt(NX_DEVICERSHIFTKEYMASK), aggregate: .shift),
        .init(code: 58, deviceMask: UInt(NX_DEVICELALTKEYMASK), aggregate: .option),
        .init(code: 61, deviceMask: UInt(NX_DEVICERALTKEYMASK), aggregate: .option),
        .init(code: 59, deviceMask: UInt(NX_DEVICELCTLKEYMASK), aggregate: .control),
        .init(code: 62, deviceMask: UInt(NX_DEVICERCTLKEYMASK), aggregate: .control),
        .init(code: 63, deviceMask: NSEvent.ModifierFlags.function.rawValue, aggregate: .function),
    ]
}

/// Owns the Core Foundation registration independently of actor-isolated UI state.
/// Core Foundation cleanup is safe even if the final owner is released off-main.
private final class NativeKeyboardEventTap {
    let tap: CFMachPort
    let source: CFRunLoopSource

    init(tap: CFMachPort, source: CFRunLoopSource) {
        self.tap = tap
        self.source = source
    }

    deinit {
        CGEvent.tapEnable(tap: tap, enable: false)
        CFMachPortInvalidate(tap)
        CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
    }
}

/// Installs an active HID-level filter ahead of session and application shortcuts.
/// Its run-loop source and all guest delivery stay on the main thread.
@MainActor
final class NativeKeyboardCapture {
    enum CaptureError: LocalizedError {
        case accessibilityRequired
        case eventTapUnavailable

        var errorDescription: String? {
            switch self {
            case .accessibilityRequired:
                return
                    "Allow Lume in System Settings → Privacy & Security → Accessibility, then try Capture Input again."
            case .eventTapUnavailable:
                return
                    "macOS could not enable input capture. System shortcuts remain with the host."
            }
        }
    }

    private var eventTap: NativeKeyboardEventTap?
    private var session: NativeKeyboardCaptureSession?
    var hasFocus: () -> Bool = { false }
    var deliver: (NSEvent) -> Void = { _ in }
    var didStop: (String) -> Void = { _ in }
    var isActive: Bool { session?.isActive == true }

    func start(promptForAccessibility: Bool = true) throws {
        guard !isActive else { return }
        // Automatic capture checks existing access silently. Only the explicit
        // Capture Input action may ask macOS to show its permission prompt.
        let trusted: Bool
        if promptForAccessibility {
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
            trusted = AXIsProcessTrustedWithOptions(options as CFDictionary)
        } else {
            trusted = AXIsProcessTrusted()
        }
        guard trusted else {
            throw CaptureError.accessibilityRequired
        }
        let mask = [CGEventType.keyDown, .keyUp, .flagsChanged].reduce(CGEventMask(0)) {
            $0 | (CGEventMask(1) << $1.rawValue)
        }
        guard
            let tap = CGEvent.tapCreate(
                // Use the earliest public tap point. A session tap would run after
                // existing HID-level shortcut filters. Do not silently fall back.
                tap: .cghidEventTap, place: .headInsertEventTap, options: .defaultTap,
                eventsOfInterest: mask,
                callback: { _, type, event, context in
                    guard let context else { return Unmanaged.passUnretained(event) }
                    let consumed = MainActor.assumeIsolated {
                        let capture = Unmanaged<NativeKeyboardCapture>.fromOpaque(context)
                            .takeUnretainedValue()
                        return capture.filter(type: type, event: event)
                    }
                    return consumed ? nil : Unmanaged.passUnretained(event)
                },
                userInfo: Unmanaged.passUnretained(self).toOpaque()
            )
        else {
            throw CaptureError.eventTapUnavailable
        }
        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            CFMachPortInvalidate(tap)
            throw CaptureError.eventTapUnavailable
        }
        eventTap = NativeKeyboardEventTap(tap: tap, source: source)
        session = NativeKeyboardCaptureSession(deliver: deliver)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    func performSwipe(_ action: NativeTrackpadSwipe.Action) {
        guard isActive, hasFocus() else { return }
        session?.performSwipe(action)
    }

    func stop() {
        eventTap = nil
        session?.stop()
        session = nil
    }

    private func filter(type: CGEventType, event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            stop()
            didStop("Input capture was interrupted — enable Capture Input to retry")
            return false
        }
        guard isActive else { return false }
        guard hasFocus() else {
            stop()
            didStop("Input capture released")
            return false
        }
        guard let keyEvent = NSEvent(cgEvent: event) else {
            stop()
            didStop("Input capture could not read an event and was released")
            return false
        }
        switch session?.handle(keyEvent) {
        case .consumed: return true
        case .release:
            stop()
            didStop("Input capture disabled")
            return true
        default: return false
        }
    }
}
