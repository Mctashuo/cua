import AppKit
import IOKit.hidsystem
import Testing

@testable import lume

@MainActor
private func capturedEvent(
    _ type: NSEvent.EventType, code: UInt16,
    flags: NSEvent.ModifierFlags = [], repeatKey: Bool = false
) throws -> NSEvent {
    try #require(
        NSEvent.keyEvent(
            with: type, location: .zero, modifierFlags: flags, timestamp: 1,
            windowNumber: 0, context: nil, characters: "a", charactersIgnoringModifiers: "a",
            isARepeat: repeatKey, keyCode: code
        ))
}

private let leftCommand = NSEvent.ModifierFlags.command.union(
    NSEvent.ModifierFlags(rawValue: UInt(NX_DEVICELCMDKEYMASK)))
private let rightCommand = NSEvent.ModifierFlags.command.union(
    NSEvent.ModifierFlags(rawValue: UInt(NX_DEVICERCMDKEYMASK)))
private let leftShift = NSEvent.ModifierFlags.shift.union(
    NSEvent.ModifierFlags(rawValue: UInt(NX_DEVICELSHIFTKEYMASK)))

@Test("Automatic keyboard capture follows fullscreen focus and rearms on the next visit")
func keyboardAutomaticCaptureFocus() {
    var focus = NativeKeyboardCaptureFocus()
    let visits: [(isFullScreen: Bool, hasFocus: Bool)] = [
        (false, true),   // Windowed focus stays manual.
        (true, false),   // Fullscreen in the background.
        (true, true),    // Switch to fullscreen.
        (true, true),    // Duplicate activation notification.
        (true, false),   // Switch away without leaving fullscreen.
        (true, true),    // Switch back to the same viewer.
        (false, true),   // Exit fullscreen.
        (true, true),    // Enter fullscreen while already focused.
    ]
    let starts = visits.map { focus.update(isFullScreen: $0.isFullScreen, hasFocus: $0.hasFocus) }
    #expect(starts == [false, false, true, false, false, true, false, true])
}

@Test("Disabling automatic capture skips fullscreen entry and refocus until a new enabled visit")
func keyboardAutomaticCaptureDisabled() {
    var focus = NativeKeyboardCaptureFocus()
    focus.automaticCaptureEnabled = false
    let entry = focus.update(isFullScreen: true, hasFocus: true)
    focus.reset()
    let refocus = focus.update(isFullScreen: true, hasFocus: true)
    focus.automaticCaptureEnabled = true
    let duplicate = focus.update(isFullScreen: true, hasFocus: true)
    focus.reset()
    let nextVisit = focus.update(isFullScreen: true, hasFocus: true)
    #expect([entry, refocus, duplicate, nextVisit] == [false, false, false, true])
}

@MainActor
@Test("Automatic keyboard capture respects the release shortcut until focus changes")
func keyboardAutomaticCaptureRelease() throws {
    var focus = NativeKeyboardCaptureFocus()
    let startsInitially = focus.update(isFullScreen: true, hasFocus: true)
    #expect(startsInitially)
    let session = NativeKeyboardCaptureSession { _ in }
    let release = try capturedEvent(.keyDown, code: 40, flags: leftCommand.union(leftShift))
    #expect(session.handle(release) == .release)
    #expect(!session.isActive)
    // App and key-window notifications can describe the same activation.
    // Neither a duplicate notification nor a queued focus callback recaptures.
    let duplicateStarts = (0..<2).map { _ in focus.update(isFullScreen: true, hasFocus: true) }
    #expect(duplicateStarts == [false, false])
    focus.reset()
    let startsOnReturn = focus.update(isFullScreen: true, hasFocus: true)
    #expect(startsOnReturn)
}

@Test("Failed automatic capture retries only after leaving and regaining guest focus")
func keyboardAutomaticCaptureRetry() {
    var focus = NativeKeyboardCaptureFocus()
    let firstAttempt = focus.update(isFullScreen: true, hasFocus: true)
    #expect(firstAttempt)
    // An unsuccessful start still counts as an attempt for this focus visit.
    let retriesInPlace = focus.update(isFullScreen: true, hasFocus: true)
    #expect(!retriesInPlace)
    focus.reset()
    // A sheet, modal window, or another first responder must keep capture off.
    let startsBehindSheet = focus.update(isFullScreen: true, hasFocus: false)
    #expect(!startsBehindSheet)
    let startsAfterSheet = focus.update(isFullScreen: true, hasFocus: true)
    #expect(startsAfterSheet)
}

@MainActor
@Test("Capture consumes the Lark shortcut and delivers its complete chord exactly once")
func keyboardCaptureLarkShortcut() throws {
    var delivered: [NSEvent] = []
    let session = NativeKeyboardCaptureSession { delivered.append($0) }
    let flags = leftCommand.union(leftShift)
    let events = [
        try capturedEvent(.flagsChanged, code: 55, flags: leftCommand),
        try capturedEvent(.flagsChanged, code: 56, flags: flags),
        try capturedEvent(.keyDown, code: 0, flags: flags),
        try capturedEvent(.keyDown, code: 0, flags: flags, repeatKey: true),
        try capturedEvent(.keyUp, code: 0, flags: flags),
        try capturedEvent(.flagsChanged, code: 56, flags: leftCommand),
        try capturedEvent(.flagsChanged, code: 55),
    ]
    for event in events { #expect(session.handle(event) == .consumed) }
    #expect(delivered.count == events.count)
    for (actual, expected) in zip(delivered, events) {
        #expect(actual === expected)
    }
    session.stop()
    #expect(delivered.count == events.count)
}

@MainActor
@Test("Capture initializes modifiers held before capture and preserves right Command")
func keyboardCaptureHeldModifiers() throws {
    var delivered: [NSEvent] = []
    let session = NativeKeyboardCaptureSession { delivered.append($0) }
    let flags = rightCommand.union(leftShift)
    let key = try capturedEvent(.keyDown, code: 0, flags: flags)
    #expect(session.handle(key) == .consumed)
    #expect(delivered.map(\.keyCode) == [54, 56, 0])
    #expect(delivered.map(\.type) == [.flagsChanged, .flagsChanged, .keyDown])
    #expect(delivered[0].modifierFlags == rightCommand)
    #expect(delivered[1].modifierFlags == flags)
    session.stop()
    #expect(delivered.map(\.keyCode) == [54, 56, 0, 0, 54, 56])
    #expect(delivered.last?.modifierFlags.isEmpty == true)
}

@MainActor
@Test("Ending capture releases held guest keys once and then passes host input through")
func keyboardCaptureStop() throws {
    var delivered: [NSEvent] = []
    let session = NativeKeyboardCaptureSession { delivered.append($0) }
    let key = try capturedEvent(.keyDown, code: 0, flags: leftCommand)
    #expect(session.handle(key) == .consumed)
    session.stop()
    #expect(delivered.map(\.type) == [.flagsChanged, .keyDown, .keyUp, .flagsChanged])
    #expect(delivered[2].keyCode == 0)
    #expect(delivered.last?.modifierFlags.isEmpty == true)
    session.stop()
    #expect(session.handle(key) == .passThrough)
    #expect(delivered.count == 4)
}

@MainActor
@Test("Only the reserved release chord exits capture; clipboard and menu chords reach the guest")
func keyboardCaptureReleaseChord() throws {
    var delivered: [NSEvent] = []
    let session = NativeKeyboardCaptureSession { delivered.append($0) }
    let flags = leftCommand.union(leftShift)
    // Shift-Command-V and Command-C are guest shortcuts in capture mode.
    for code: UInt16 in [9, 8, 0] {
        #expect(session.handle(try capturedEvent(.keyDown, code: code, flags: flags)) == .consumed)
        #expect(session.handle(try capturedEvent(.keyUp, code: code, flags: flags)) == .consumed)
    }
    // Control-Shift-Command-K is not the reserved chord.
    let extraFlags = flags.union(.control).union(
        NSEvent.ModifierFlags(rawValue: UInt(NX_DEVICELCTLKEYMASK)))
    #expect(
        session.handle(try capturedEvent(.flagsChanged, code: 59, flags: extraFlags)) == .consumed)
    #expect(session.handle(try capturedEvent(.keyDown, code: 40, flags: extraFlags)) == .consumed)
    #expect(session.handle(try capturedEvent(.keyUp, code: 40, flags: extraFlags)) == .consumed)
    #expect(session.handle(try capturedEvent(.flagsChanged, code: 59, flags: flags)) == .consumed)
    let beforeRelease = delivered.count
    #expect(session.handle(try capturedEvent(.keyDown, code: 40, flags: flags)) == .release)
    #expect(!session.isActive)
    #expect(delivered.dropFirst(beforeRelease).allSatisfy { $0.type == .flagsChanged })
    #expect(delivered.last?.modifierFlags.isEmpty == true)
}

@MainActor
@Test("Releasing both Command keys keeps Command down until the last side is released")
func keyboardCaptureBothCommandKeys() throws {
    var delivered: [NSEvent] = []
    let session = NativeKeyboardCaptureSession { delivered.append($0) }
    let flags = leftCommand.union(rightCommand)
    #expect(session.handle(try capturedEvent(.flagsChanged, code: 54, flags: flags)) == .consumed)
    session.stop()
    #expect(delivered.map(\.keyCode) == [55, 54, 55, 54])
    #expect(delivered[2].modifierFlags == rightCommand)
    #expect(delivered[3].modifierFlags.isEmpty)
}

@MainActor
@Test("Host clipboard bridging matches only plain Command-C/V")
func keyboardCaptureClipboardModifiers() throws {
    #expect(
        NativeClipboardShortcut.matching(try capturedEvent(.keyDown, code: 8, flags: leftCommand))
            == .copy)
    #expect(
        NativeClipboardShortcut.matching(try capturedEvent(.keyDown, code: 9, flags: rightCommand))
            == .paste)
    for extra: NSEvent.ModifierFlags in [.shift, .control, .option] {
        for code: UInt16 in [8, 9] {
            #expect(
                NativeClipboardShortcut.matching(
                    try capturedEvent(.keyDown, code: code, flags: leftCommand.union(extra))) == nil
            )
        }
    }
}
