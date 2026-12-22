import AppKit

/// Living in the Dock without getting in the way.
@MainActor
enum Dock {
    private static var before: NSRunningApplication?

    /// Remembers which app was in front before Paraglide.
    static func watch() {
        let me = NSRunningApplication.current
        if let f = NSWorkspace.shared.frontmostApplication, f != me { before = f }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { n in
            guard let a = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication, a != me else { return }
            MainActor.assumeIsolated { before = a }
        }
    }

    /// Clicking a Dock icon brings that app forward. Hand the front back first: Paraglide works on the other app, and the bar can take keys without being in front.
    static func giveBack(_ then: @escaping @MainActor () -> Void) {
        guard NSApp.isActive, let b = before, !b.isTerminated else { return then() }
        NSApp.yieldActivation(to: b)
        b.activate(from: .current)
        Task { @MainActor in
            for _ in 0..<40 where NSApp.isActive { try? await Task.sleep(for: .milliseconds(10)) }
            then()
        }
    }

    /// The middle of our Dock icon, in screen coordinates. With the Dock hidden, the edge it hides behind.
    static func spot() -> NSPoint? {
        let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main
        guard let area = screen?.frame else { return nil }
        let main = CGDisplayBounds(CGMainDisplayID()).height
        func inside(_ p: NSPoint) -> NSPoint { NSPoint(x: min(max(p.x, area.minX + 24), area.maxX - 24), y: min(max(p.y, area.minY + 6), area.maxY - 24)) }
        guard AXIsProcessTrusted(), let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else { return inside(NSPoint(x: area.midX, y: area.minY)) }
        func get<T>(_ e: AXUIElement, _ n: String) -> T? { var v: CFTypeRef?; return AXUIElementCopyAttributeValue(e, n as CFString, &v) == .success ? v as? T : nil }
        let app = AXUIElementCreateApplication(dock.processIdentifier); AXUIElementSetMessagingTimeout(app, 0.1)
        let lists: [AXUIElement] = get(app, kAXChildrenAttribute) ?? []
        for item in lists.flatMap({ get($0, kAXChildrenAttribute) as [AXUIElement]? ?? [] }) where get(item, kAXTitleAttribute) as String? == "Paraglide" {
            var p = CGPoint.zero, s = CGSize.zero
            guard let a: AXValue = get(item, kAXPositionAttribute), let b: AXValue = get(item, kAXSizeAttribute) else { break }
            AXValueGetValue(a, .cgPoint, &p); AXValueGetValue(b, .cgSize, &s)
            return inside(NSPoint(x: p.x + s.width / 2, y: main - (p.y + s.height / 2)))
        }
        return inside(NSPoint(x: area.midX, y: area.minY))
    }
}
