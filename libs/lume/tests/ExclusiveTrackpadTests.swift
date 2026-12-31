import Foundation
import Testing

@testable import lume

private final class TestTrackpad: TrackpadParameters {
    var values: [String: NSNumber] = [
        "TrackpadFourFingerHorizSwipeGesture": 2, "TrackpadThreeFingerDrag": true,
        "TrackpadThreeFingerVertSwipeGesture": 0, "TrackpadRightClick": true,
        "TrackpadTwoFingerFromRightEdgeSwipeGesture": 3,
    ]
    var failAt: Int?
    var writes = 0

    func read(_ key: String) -> NSNumber? { values[key] }
    func verify(_ expected: [String: NSNumber]) throws {
        guard expected.allSatisfy({ values[$0.key] == $0.value }) else {
            throw TrackpadLease.Failure.unavailable
        }
    }

    func write(_ key: String, _ value: NSNumber) throws {
        writes += 1
        if failAt == writes { throw TrackpadLease.Failure.unavailable }
        values[key] = value
    }
}

private func withTestLease(_ test: (TestTrackpad, TrackpadLease) throws -> Void) throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let fake = TestTrackpad()
    try test(fake, TrackpadLease(parameters: fake, directory: folder))
}

@Test("Exclusive trackpad restores typed settings and rejects competing viewers")
func exclusiveTrackpadLease() throws {
    try withTestLease { fake, lease in
        let original = fake.values
        try lease.capture {
            #expect(fake.values["TrackpadFourFingerHorizSwipeGesture"] == 0)
            #expect(fake.values["TrackpadThreeFingerDrag"] == false)
            #expect(fake.values["TrackpadRightClick"] == true)
            do {
                try lease.capture {}
                Issue.record("Expected busy")
            } catch TrackpadLease.Failure.busy {}
        }
        #expect(fake.values == original)
        let drag = try #require(fake.values["TrackpadThreeFingerDrag"])
        #expect(CFGetTypeID(drag) == CFBooleanGetTypeID())
        #expect(fake.writes == 6)
    }
}

@Test("A partial activation rolls back")
func exclusiveTrackpadPartialFailure() throws {
    try withTestLease { fake, lease in
        let original = fake.values
        fake.failAt = 2
        do {
            try lease.capture {}
            Issue.record("Expected unavailable")
        } catch TrackpadLease.Failure.unavailable {}
        #expect(fake.values == original)
        do {
            try lease.capture { throw CocoaError(.fileWriteUnknown) }
            Issue.record("Expected release failure")
        } catch CocoaError.fileWriteUnknown {}
        #expect(fake.values == original)
    }
}

@Test("Recovery retries failed writes and preserves a newer host setting")
func exclusiveTrackpadInterruptedRestore() throws {
    try withTestLease { fake, lease in
        let original = fake.values
        fake.failAt = 4
        do {
            try lease.capture {}
            Issue.record("Expected restore")
        } catch TrackpadLease.Failure.restore {}
        try lease.withLock { try lease.restore() }
        #expect(fake.values == original)
        try lease.capture { fake.values["TrackpadFourFingerHorizSwipeGesture"] = 1 }
        #expect(fake.values["TrackpadFourFingerHorizSwipeGesture"] == 1)
    }
}

@Test("A viewer that lets go during setup leaves the host settings as they were")
func exclusiveTrackpadReleasedDuringSetup() throws {
    try withTestLease { fake, lease in
        let original = fake.values
        // Released before the first write, then between two writes.
        for allowedWrites in [0, 1] {
            fake.writes = 0
            do {
                try lease.capture(isReleased: { fake.writes >= allowedWrites }) {
                    Issue.record("Expected no capture")
                }
                Issue.record("Expected released")
            } catch TrackpadLease.Failure.released {}
            #expect(fake.writes == allowedWrites * 2)
            #expect(fake.values == original)
        }
    }
}

@Test("The next viewer waits while the last one restores the host settings")
func exclusiveTrackpadWaitsForRestore() throws {
    try withTestLease { fake, lease in
        var polls = 0
        var held: Int32 = -1
        try lease.withLock {}
        held = open(lease.directory.appendingPathComponent("lock").path, O_RDWR | O_CLOEXEC)
        #expect(flock(held, LOCK_EX | LOCK_NB) == 0)
        var captured = false
        try lease.capture(
            patience: 10,
            isReleased: {
                polls += 1
                if polls == 2 { close(held) }
                return false
            }
        ) { captured = true }
        #expect(captured)

        // One that lets go while waiting stops waiting.
        try lease.withLock {
            do {
                try lease.capture(patience: 10, isReleased: { true }) {}
                Issue.record("Expected released")
            } catch TrackpadLease.Failure.released {}
        }
    }
}
