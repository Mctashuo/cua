import AppKit
import IOKit.hidsystem
import Testing

@testable import lume

@MainActor
@Test("Guest clipboard keyboard events press and release Command around the key")
func guestClipboardKeyboardEvents() throws {
    for (character, code): (Character, UInt16) in [("c", 8), ("v", 9)] {
        let events = try GuestClipboardKeyboard.events(for: character, windowNumber: 7)
        #expect(events.map(\.type) == [.flagsChanged, .keyDown, .keyUp, .flagsChanged])
        #expect(events.map(\.keyCode) == [55, code, code, 55])
        #expect(events.prefix(3).allSatisfy { $0.modifierFlags.contains(.command) })
        #expect(events.prefix(3).allSatisfy {
            $0.modifierFlags.rawValue & UInt(NX_DEVICELCMDKEYMASK) != 0
        })
        #expect(events.last?.modifierFlags.isEmpty == true)
    }
}
