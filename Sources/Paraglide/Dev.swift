import Foundation

/// Switches for testing: `--stdin` takes orders and answers approvals from another program. Whoever starts the app could use them,
/// with all of its permissions, so they exist only in debug builds (`swift build`). The app people install has none of them.
enum Dev {
    #if DEBUG
    static func has(_ flag: String) -> Bool { CommandLine.arguments.contains(flag) }
    static func value(_ flag: String) -> String? {
        CommandLine.arguments.firstIndex(of: flag).flatMap { $0 + 1 < CommandLine.arguments.count ? CommandLine.arguments[$0 + 1] : nil }
    }
    #else
    static func has(_ flag: String) -> Bool { false }
    static func value(_ flag: String) -> String? { nil }
    #endif
}
