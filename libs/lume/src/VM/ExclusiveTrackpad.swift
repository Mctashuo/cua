import Darwin
import Foundation
import IOKit.hidsystem

/// The helper changes only settings that compete with the native viewer.
protocol TrackpadParameters {
    func read(_ key: String) throws -> NSNumber?
    func write(_ key: String, _ value: NSNumber) throws
    func verify(_ values: [String: NSNumber]) throws
}

/// System Settings uses this private backend to notify both WindowServer and
/// the device. Writing IOHIDSystem alone leaves the trackpad gesture map intact.
/// Check every accessor before touching settings and fall back to normal capture
/// when the installed macOS version does not expose them.
private final class HostTrackpadParameters: TrackpadParameters {
    private let backend: NSObject
    static let names = [
        "TrackpadThreeFingerHorizSwipeGesture": "threeFingerHorizSwipe",
        "TrackpadThreeFingerVertSwipeGesture": "threeFingerVertSwipe",
        "TrackpadFourFingerHorizSwipeGesture": "fourFingerHorizSwipe",
        "TrackpadFourFingerVertSwipeGesture": "fourFingerVertSwipe",
        "TrackpadThreeFingerDrag": "threeFingerDrag",
        "TrackpadFourFingerPinchGesture": "multiFingerPinch",
        "TrackpadTwoFingerFromRightEdgeSwipeGesture": "twoFingerFromRightEdgeSwipe",
    ]

    init() throws {
        let path = "/System/Library/PrivateFrameworks/PreferencePanesSupport.framework/PreferencePanesSupport"
        guard dlopen(path, RTLD_LAZY) != nil,
            let cls = NSClassFromString("MTTGestureBackEnd") as? NSObject.Type
        else { throw TrackpadLease.Failure.unavailable }
        backend = cls.init()
        for name in Array(Self.names.values) + ["shouldSyncChangesToCloud", "allowToCoalesce"] {
            let setter = "set" + name.prefix(1).uppercased() + name.dropFirst() + ":"
            guard backend.responds(to: NSSelectorFromString(name)),
                backend.responds(to: NSSelectorFromString(setter))
            else { throw TrackpadLease.Failure.unavailable }
        }
        backend.setValue(false, forKey: "shouldSyncChangesToCloud")
        backend.setValue(false, forKey: "allowToCoalesce")
        guard backend.value(forKey: "shouldSyncChangesToCloud") as? Bool == false else {
            throw TrackpadLease.Failure.unavailable
        }
    }

    func read(_ key: String) throws -> NSNumber? {
        guard let name = Self.names[key] else { return nil }
        return backend.value(forKey: name) as? NSNumber
    }

    func write(_ key: String, _ value: NSNumber) throws {
        guard let name = Self.names[key] else { throw TrackpadLease.Failure.unavailable }
        backend.setValue(value, forKey: name)
        guard try read(key) == value else { throw TrackpadLease.Failure.unavailable }
    }

    private func properties(_ service: String, _ key: String) -> [String: Any]? {
        let device = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(service))
        guard device != 0 else { return nil }
        defer { IOObjectRelease(device) }
        return IORegistryEntryCreateCFProperty(device, key as CFString, nil, 0)?
            .takeRetainedValue() as? [String: Any]
    }

    func verify(_ values: [String: NSNumber]) throws {
        // Settings delivery is asynchronous. Allow the helper's main queue to
        // drain before checking the driver's values or closing the journal.
        var expected = values
        // The settings panel exposes a single pinch control for both counts.
        expected["TrackpadFiveFingerPinchGesture"] = values["TrackpadFourFingerPinchGesture"]
        for _ in 0..<15 {
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
            guard let device = properties("AppleMultitouchDevice", "MultitouchPreferences"),
                expected.allSatisfy({ device[$0.key] as? NSNumber == $0.value })
            else { continue }
            return
        }
        throw TrackpadLease.Failure.unavailable
    }

    // System Settings sometimes serializes the live drag flag as Int instead
    // of Bool. Keep the original representation without changing its meaning.
    func dragParameter() -> NSNumber? {
        properties("IOHIDSystem", "HIDParameters")?["TrackpadThreeFingerDrag"] as? NSNumber
    }

    func restoreDragType(_ original: NSNumber) throws {
        guard let current = dragParameter(), current == original,
            CFGetTypeID(current) != CFGetTypeID(original) else { return }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOHIDSystem"))
        guard service != 0 else { throw TrackpadLease.Failure.restore }
        defer { IOObjectRelease(service) }
        var connection: io_connect_t = 0
        guard IOServiceOpen(service, mach_task_self_, UInt32(kIOHIDParamConnectType), &connection)
            == KERN_SUCCESS else { throw TrackpadLease.Failure.restore }
        defer { IOServiceClose(connection) }
        guard IOHIDSetCFTypeParameter(connection, "TrackpadThreeFingerDrag" as CFString, original)
            == KERN_SUCCESS else { throw TrackpadLease.Failure.restore }
    }
}

struct TrackpadLease {
    enum Failure: Error { case busy, unavailable, restore, released }
    private static let keys = HostTrackpadParameters.names.keys.sorted()

    let parameters: TrackpadParameters
    let directory: URL
    private var journal: URL { directory.appendingPathComponent("original.plist") }

    // A second viewer must not take a snapshot of the first viewer's overrides.
    // One that lost focus holds the lock a little longer to restore its
    // settings, so the next viewer may wait up to `patience` seconds.
    func withLock(
        patience: TimeInterval = 0, isReleased: () -> Bool = { false }, _ body: () throws -> Void
    ) throws {
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let fd = open(directory.appendingPathComponent("lock").path,
                      O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw Failure.unavailable }
        defer { close(fd) }
        let deadline = ProcessInfo.processInfo.systemUptime + patience
        while flock(fd, LOCK_EX | LOCK_NB) != 0 {
            guard !isReleased() else { throw Failure.released }
            guard ProcessInfo.processInfo.systemUptime < deadline else { throw Failure.busy }
            usleep(50_000)
        }
        try body()
    }

    /// Run only while holding the lock. An interrupted helper leaves the
    /// original values available to the viewer or the next launch.
    func restore() throws {
        guard FileManager.default.fileExists(atPath: journal.path) else { return }
        let data = try Data(contentsOf: journal)
        guard let saved = try PropertyListSerialization.propertyList(
            from: data, format: nil) as? [String: NSNumber],
            saved.keys.allSatisfy({ Self.keys.contains($0) || $0 == "dragParameter" }) else { throw Failure.restore }

        var failed = false
        var expected: [String: NSNumber] = [:]
        for (key, original) in saved where key != "dragParameter" {
            do {
                guard let current = try parameters.read(key) else { throw Failure.restore }
                // Preserve any newer nonzero choice made in System Settings.
                if current.intValue == 0 { try parameters.write(key, original) }
                expected[key] = current.intValue == 0 ? original : current
            } catch { failed = true }
        }
        try parameters.verify(expected)
        if let original = saved["dragParameter"] {
            try (parameters as? HostTrackpadParameters)?.restoreDragType(original)
        }
        guard !failed else { throw Failure.restore }
        try FileManager.default.removeItem(at: journal)
    }

    /// `isReleased` tells whether the viewer already gave up the capture. No
    /// host setting changes after that.
    func capture(
        patience: TimeInterval = 0, isReleased: () -> Bool = { false },
        untilReleased: () throws -> Void
    ) throws {
        try withLock(patience: patience, isReleased: isReleased) {
            try restore()
            var saved: [String: NSNumber] = [:]
            var supported = false
            for key in Self.keys {
                guard let value = try parameters.read(key) else { continue }
                supported = true
                if value.intValue != 0 { saved[key] = value }
            }
            guard supported else { throw Failure.unavailable }
            // Refuse mismatched or unavailable hardware before changing any setting.
            try parameters.verify(saved)
            var snapshot = saved
            if saved["TrackpadThreeFingerDrag"] != nil {
                snapshot["dragParameter"] = (parameters as? HostTrackpadParameters)?.dragParameter()
            }
            guard !isReleased() else { throw Failure.released }
            let data = try PropertyListSerialization.data(
                fromPropertyList: snapshot, format: .binary, options: 0)
            try data.write(to: journal, options: .atomic)
            do {
                for (key, value) in saved {
                    guard !isReleased() else { throw Failure.released }
                    let off = CFGetTypeID(value) == CFBooleanGetTypeID()
                        ? NSNumber(value: false) : NSNumber(value: 0)
                    try parameters.write(key, off)
                }
                try parameters.verify(saved.mapValues { _ in NSNumber(value: 0) })
                try untilReleased()
            } catch {
                try restore()
                throw error
            }
            try restore()
        }
    }
}

/// Run the lease in a separate process. EOF on stdin is the release signal,
/// including when the viewer crashes or is killed without running cleanup.
enum TrackpadGuardian {
    static let argument = "--lume-trackpad-guardian"

    static let directory = URL.applicationSupportDirectory
        .appendingPathComponent("com.trycua.lume/Trackpad", isDirectory: true)

    static func recover() throws {
        let folder = directory
        guard FileManager.default.fileExists(atPath: folder.appendingPathComponent("original.plist").path)
        else { return }
        let lease = TrackpadLease(parameters: try HostTrackpadParameters(), directory: folder)
        do { try lease.withLock { try lease.restore() } }
        catch TrackpadLease.Failure.busy { return } // A live guardian owns it.
    }

    /// Whether the viewer closed its end of the pipe.
    private static func inputIsClosed() -> Bool {
        var input = pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0)
        return poll(&input, 1, 0) > 0 && input.revents & Int16(POLLHUP) != 0
    }

    static func run() -> Int32 {
        signal(SIGPIPE, SIG_IGN)
        signal(SIGHUP, SIG_IGN)
        signal(SIGINT, SIG_IGN)
        signal(SIGTERM, SIG_IGN)
        do {
            var info = stat()
            guard fstat(STDIN_FILENO, &info) == 0, info.st_mode & S_IFMT == S_IFIFO,
                readLine() == "capture" else { return EXIT_FAILURE }
            let lease = TrackpadLease(parameters: try HostTrackpadParameters(), directory: directory)
            try lease.capture(patience: 3, isReleased: inputIsClosed) {
                try FileHandle.standardOutput.write(contentsOf: Data([1]))
                _ = readLine()
            }
            return EXIT_SUCCESS
        } catch TrackpadLease.Failure.released {
            return EXIT_SUCCESS
        } catch {
            return EXIT_FAILURE
        }
    }
}

@MainActor
final class ExclusiveTrackpad {
    enum State { case off, starting, active, unavailable, restoreFailed }
    private var requested = false
    private var running = false
    private var writer: FileHandle?
    private(set) var state = State.off {
        didSet { if state != oldValue { onChange?(state) } }
    }
    var onChange: ((State) -> Void)?

    deinit { try? writer?.close() }

    func setEnabled(_ enabled: Bool) {
        guard enabled != requested else { return }
        requested = enabled
        if enabled {
            state = .starting
            // Wait for an earlier release to finish before reacquiring.
            if !running { start() }
        } else {
            try? writer?.close()
            writer = nil
            state = .off
        }
    }

    private func start() {
        let child = Process()
        child.executableURL = Bundle.main.executableURL
        child.arguments = [TrackpadGuardian.argument]
        let input = Pipe()
        let output = Pipe()
        child.standardInput = input
        child.standardOutput = output
        let handle = input.fileHandleForWriting
        _ = fcntl(handle.fileDescriptor, F_SETNOSIGPIPE, 1)
        do {
            try child.run()
        } catch {
            state = .unavailable
            return
        }
        running = true
        writer = handle
        do {
            try handle.write(contentsOf: Data("capture\n".utf8))
        } catch {
            try? handle.close()
        }
        // The HID event tap runs on the main thread. Never block it on a
        // child handshake, a preference write or a process exit.
        let reader = output.fileHandleForReading
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            if (try? reader.read(upToCount: 1)) == Data([1]) {
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.writer != nil else { return }
                    self.state = .active
                }
            }
            child.waitUntilExit()
            let failed = child.terminationStatus != EXIT_SUCCESS
            DispatchQueue.main.async { [weak self] in
                let restored = !failed || (try? TrackpadGuardian.recover()) != nil
                guard let self else { return }
                self.running = false
                let released = self.writer == nil
                self.writer = nil
                if !restored {
                    self.state = .restoreFailed
                } else if self.requested {
                    if released { self.start() } else { self.state = .unavailable }
                }
            }
        }
    }
}
