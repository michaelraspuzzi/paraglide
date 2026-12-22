import Foundation

/// Tells a hand on the mouse from a nudge of the desk. Net distance, so jitter never adds up.
/// Idea from Spacedive (MIT, Abuzar Akhtar).
public struct Takeover {
    public var distance = 40.0, pause = 0.3
    private var dx = 0.0, dy = 0.0, last = -Double.infinity, countsFrom = -Double.infinity
    public init() {}
    /// People are often still moving the mouse when they press Return; that is not a takeover.
    public mutating func taskStarted(at now: Double, grace: Double = 1.0) { dx = 0; dy = 0; countsFrom = now + grace }
    public mutating func moved(_ x: Double, _ y: Double, at now: Double) -> Bool {
        if now - last > pause { dx = 0; dy = 0 }
        last = now
        guard now >= countsFrom else { return false }
        dx += x; dy += y
        return (dx * dx + dy * dy).squareRoot() >= distance
    }
}
