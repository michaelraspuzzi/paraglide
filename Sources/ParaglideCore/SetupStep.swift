/// What first launch still needs, one thing at a time.
public enum SetupStep: String, CaseIterable, Sendable {
    case claude, hands, voice, sight, restart, done
    /// The steps the user sees as dots.
    public static let shown: [SetupStep] = [.claude, .hands, .voice, .sight]
}

public struct SetupState: Equatable, Sendable {
    /// Claude Code is installed and logged in.
    public var claude = false
    public var hands = false
    public var voice = false, voiceSkipped = false
    /// Allowed in System Settings, and usable by this very process. macOS only tells a running app after a restart.
    public var sight = false, sightLive = false
    public init() {}

    /// Seeing the screen comes last, because macOS restarts the app after it.
    public var next: SetupStep {
        if !claude { return .claude }
        if !hands { return .hands }
        if !voice, !voiceSkipped { return .voice }
        if !sight, !sightLive { return .sight }
        return sightLive ? .done : .restart
    }
    public mutating func grant(_ s: String) {
        switch s { case "claude": claude = true; case "hands": hands = true; case "voice": voice = true; case "skip": voiceSkipped = true; case "sight": sight = true; case "live": sight = true; sightLive = true; default: break }
    }
}
