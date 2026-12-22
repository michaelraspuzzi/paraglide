import AppKit
import ParaglideCore

/// Stands between the user and Paraglide's hands. The tap runs on its own thread and sees the user's
/// input before any app does. The moment it is real input, nothing more from Paraglide gets out: not one key.
final class Gate: @unchecked Sendable {
    static let shared = Gate()
    enum Verdict { case pause(String), stop }
    private let lock = NSLock()
    private var armed = false, working = false, blocked = false, barKey = false, dragging = false, bar: [CGRect] = [], touch = -10.0, hit = -10.0, holdUntil = 0.0, takeover = Takeover(), tap: CFMachPort?
    private(set) var dropped = 0
    private var hand = CGPoint.zero
    /// How far the user's own hand has moved the mouse, ever. Compare two readings.
    var handMoved: CGPoint { lock.withLock { hand } }
    var onVerdict: ((Verdict) -> Void)?       // main queue

    /// When the user last did anything, moves included.
    var lastTouch: Double { lock.withLock { touch } }
    /// The same without mouse movement: clicks, keys and scrolling, which change what is on screen.
    var lastHit: Double { lock.withLock { hit } }
    func set(working w: Bool) { lock.withLock { working = w; if !w { armed = false } } }
    func set(barKey k: Bool, parts: [CGRect]) { lock.withLock { barKey = k; bar = parts } }
    func set(dragging d: Bool) { lock.withLock { dragging = d; takeover = Takeover(); takeover.distance = 10; takeover.taskStarted(at: Eyes.now, grace: 0) } }
    /// Hands are in use from here on, so a click, key or scroll means "mine".
    func arm(grace: Double = 0) { lock.withLock { if !armed { armed = true; takeover = Takeover(); takeover.distance = 10; takeover.taskStarted(at: Eyes.now, grace: grace) } } }
    /// A click waits for a gap in the user's own mouse movement, but not for long.
    func steady(limit: Double) async throws { let t0 = Eyes.now; while Eyes.now - t0 < limit, lock.withLock({ armed && Eyes.now < holdUntil }) { try await Task.sleep(for: .milliseconds(4)) }; try Task.checkCancellation() }
    func disarm() { lock.withLock { armed = false } }
    func close() { lock.withLock { blocked = true } }
    func open() { lock.withLock { blocked = false; armed = false } }

    /// Every event Paraglide makes goes through here. Releases always pass, so nothing stays held down.
    @discardableResult func post(_ e: CGEvent) -> Bool {
        lock.lock(); defer { lock.unlock() }
        if blocked, ![.leftMouseUp, .rightMouseUp, .keyUp].contains(e.type) { dropped += 1; return false }
        e.post(tap: .cghidEventTap); return true
    }

    /// Needs Accessibility; false until it is granted.
    func start() -> Bool {
        if tap != nil { return true }
        // Trying without it makes macOS put up its own pop-up, every time.
        guard AXIsProcessTrusted() else { return false }
        let types: [CGEventType] = [.mouseMoved, .leftMouseDragged, .leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown, .scrollWheel]
        // An active tap (it never touches the user's events) holds the event until we have looked, which gives the ordering.
        guard let t = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: types.reduce(0) { $0 | 1 << CGEventMask($1.rawValue) }, callback: { _, type, e, me in
            Unmanaged<Gate>.fromOpaque(me!).takeUnretainedValue().saw(type, e) ? Unmanaged.passUnretained(e) : nil
        }, userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return false }
        tap = t
        let thread = Thread { CFRunLoopAddSource(CFRunLoopGetCurrent(), CFMachPortCreateRunLoopSource(nil, t, 0), .commonModes); CFRunLoopRun() }
        thread.qualityOfService = .userInteractive; thread.name = "paraglide.gate"; thread.start()
        return true
    }

    /// False means: throw this event away. Only ever Paraglide's own.
    private func saw(_ type: CGEventType, _ e: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput { if let tap { CGEvent.tapEnable(tap: tap, enable: true) }; return true }
        if e.getIntegerValueField(.eventSourceUserData) == Hands.tag {
            // Keys Paraglide had already sent, still in line behind the user's click or key. Releases always pass.
            guard [.keyDown, .leftMouseDown, .rightMouseDown, .scrollWheel].contains(type) else { return true }
            return lock.withLock { if blocked { dropped += 1 }; return !blocked }
        }
        lock.lock()
        let now = Eyes.now, isKey = type == .keyDown, code = isKey ? e.getIntegerValueField(.keyboardEventKeycode) : 0
        let onBar = !isKey && bar.contains { $0.contains(e.location) }
        // The shortcut that opens the bar, and typing in the bar, are talking to Paraglide, not taking over.
        let toGlide = onBar || (isKey && (barKey || (code == 49 && e.flags.contains(.maskControl))))
        if type == .mouseMoved || type == .leftMouseDragged { hand.x += e.getDoubleValueField(.mouseEventDeltaX); hand.y += e.getDoubleValueField(.mouseEventDeltaY) }
        if !toGlide { touch = now; if type != .mouseMoved { hit = now } }
        var v: Verdict?
        if working, !blocked, !toGlide {
            if isKey, code == 53 { v = .stop }
            else if armed {
                if type == .mouseMoved || type == .leftMouseDragged {
                    // Claude has a pointer of its own, so yours is free to move. Only a drag needs the real one.
                    holdUntil = now + 0.05
                    if dragging, !barKey, takeover.moved(e.getDoubleValueField(.mouseEventDeltaX), e.getDoubleValueField(.mouseEventDeltaY), at: now) { v = .pause("You have the mouse") }
                } else { v = .pause(isKey ? "You're typing" : "You clicked") }
            }
            if v != nil { blocked = true }
        }
        lock.unlock()
        if let v { DispatchQueue.main.async { self.onVerdict?(v) } }
        return true
    }
}
