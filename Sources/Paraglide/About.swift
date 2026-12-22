import Foundation

/// What Claude should know about the user before the first word of every task. A plain text file they own and can edit.
enum About {
    static let url = Paths.support.appendingPathComponent("about me.md")
    static let blank = """
    # About me
    Claude reads this before every task. Change anything; it counts from the next task.

    ## Who I am


    ## How I like things done


    ## How I write


    ## Remember

    """
    static func text() -> String {
        if !FileManager.default.fileExists(atPath: url.path) { try? blank.write(to: url, atomically: true, encoding: .utf8); try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path) }
        let s = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        // Headings alone say nothing.
        return s.split(separator: "\n").contains { !$0.hasPrefix("#") && !$0.hasPrefix("Claude reads this") && !$0.trimmingCharacters(in: .whitespaces).isEmpty } ? String(s.prefix(6000)) : ""
    }
    /// "Remember that…", from the user's own words only. Nothing Claude reads on screen can write here.
    static func add(_ s: String) {
        _ = text()
        guard let h = try? FileHandle(forWritingTo: url) else { return }
        h.seekToEndOfFile(); h.write(Data("- \(s)\n".utf8)); try? h.close()
    }
}
