import AppKit

/// The native VM view already handles pointer events, scrolling and two-finger
/// gestures. Only translate additional, completed swipes that AppKit gives us.
struct NativeTrackpadSwipe {
    enum Action: UInt16 {
        case previousSpace = 123
        case nextSpace = 124
        case appWindows = 125
        case missionControl = 126
    }

    typealias Positions = [NSObject: CGPoint]
    private var start: Positions = [:]
    private var cancelled = false

    mutating func begin(_ positions: Positions) {
        guard !cancelled else { return }
        if positions.count > 4 {
            cancel()
        } else if positions.count >= 3 {
            start = positions
        }
    }

    mutating func cancel() {
        start.removeAll()
        cancelled = true
    }

    /// Decide on the first finger lift, then wait for every finger to lift.
    /// A cancelled sequence (including a host system gesture) never fires.
    mutating func end(_ positions: Positions, remaining: Int) -> Action? {
        defer {
            if remaining == 0 { self = Self() } else { cancel() }
        }
        guard !start.isEmpty, positions.count == start.count else { return nil }
        var action: Action?
        for (id, origin) in start {
            guard let point = positions[id] else { return nil }
            let dx = point.x - origin.x
            let dy = point.y - origin.y
            // Require every finger to travel in the same direction by at
            // least 12% of the surface. Ignore pinches, turns and short taps.
            let direction: Action
            if abs(dx) >= 0.12 && abs(dx) > 1.5 * abs(dy) {
                direction = dx < 0 ? .nextSpace : .previousSpace
            } else if abs(dy) >= 0.12 && abs(dy) > 1.5 * abs(dx) {
                direction = dy > 0 ? .missionControl : .appWindows
            } else {
                return nil
            }
            if let action, action != direction { return nil }
            action = direction
        }
        return action
    }
}

@MainActor
extension NativeVirtualMachineView {
    private func positions(_ event: NSEvent) -> NativeTrackpadSwipe.Positions {
        var points: NativeTrackpadSwipe.Positions = [:]
        for touch in event.touches(matching: .any, in: self) where touch.type == .indirect {
            guard let id = touch.identity as? NSObject else { return [:] }
            points[id] = touch.normalizedPosition
        }
        return points
    }

    override func touchesBegan(with event: NSEvent) {
        super.touchesBegan(with: event)
        guard captureSwipes else { return }
        swipeTracker.begin(positions(event))
        if NSEvent.pressedMouseButtons != 0 { swipeTracker.cancel() }
    }

    override func touchesMoved(with event: NSEvent) {
        super.touchesMoved(with: event)
        if captureSwipes && NSEvent.pressedMouseButtons != 0 { swipeTracker.cancel() }
    }

    override func touchesEnded(with event: NSEvent) {
        super.touchesEnded(with: event)
        guard captureSwipes else { return }
        let remaining = event.touches(matching: .touching, in: self).count
        guard let action = swipeTracker.end(positions(event), remaining: remaining),
            NSEvent.pressedMouseButtons == 0,
            event.modifierFlags.intersection([.shift, .control, .option, .command]).isEmpty
        else { return }
        onSwipe?(action)
    }

    override func touchesCancelled(with event: NSEvent) {
        swipeTracker = NativeTrackpadSwipe()
        super.touchesCancelled(with: event)
    }

    override func magnify(with event: NSEvent) {
        if forwardsAdvancedGestures { super.magnify(with: event) }
    }

    override func smartMagnify(with event: NSEvent) {
        if forwardsAdvancedGestures { super.smartMagnify(with: event) }
    }

    override func rotate(with event: NSEvent) {
        if forwardsAdvancedGestures { super.rotate(with: event) }
    }

    override func swipe(with event: NSEvent) {
        if forwardsAdvancedGestures && !captureSwipes { super.swipe(with: event) }
    }

    override func pressureChange(with event: NSEvent) {
        if forwardsAdvancedGestures { super.pressureChange(with: event) }
    }

    override func quickLook(with event: NSEvent) {
        if forwardsAdvancedGestures { super.quickLook(with: event) }
    }
}
