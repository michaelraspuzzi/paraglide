import Foundation

/// Knowing when someone has finished talking, and what they most likely said.
public enum Spoken {
    /// Words nobody ends a request with.
    static let open: Set<String> = ["a", "an", "the", "and", "or", "but", "to", "from", "in", "on", "at", "of", "for", "with", "by", "into", "about", "my", "your", "his", "her", "their", "our", "this", "these", "that", "then",
                                    "so", "because", "if", "when", "which", "who", "is", "are", "was", "um", "uh", "like", "also", "please", "called", "named", "say", "saying", "send", "open", "find", "grab", "i", "we", "it's", "i'm"]
    /// How much real quiet, in seconds, means the user is done. People stop to think in the middle of a sentence.
    public static func pause(after text: String) -> Double {
        // Stop, yes, no and keep going are whole requests. "Open messages" may be the start of a longer one.
        switch Reflex.match(text) { case .stop, .yes, .no, .resume: return 0.5; default: break }
        let w = text.lowercased().split(separator: " ").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ".,!?…")) }
        guard let last = w.last(where: { !$0.isEmpty }) else { return 2.4 }
        if open.contains(last) || text.hasSuffix(",") || text.hasSuffix("…") { return 2.6 }
        return w.count < 4 ? 1.9 : 1.3
    }
    /// Two recognizers heard the same sound. One line for Claude when they agree, both when they do not.
    public static func differ(_ a: String, _ b: String) -> Bool { !b.isEmpty && Names.words(a) != Names.words(b) }

    /// Names worth listening for: capitalized words that do not merely start a sentence, most recent text last.
    public static func names(in texts: [String], limit: Int = 90) -> [String] {
        var out: [String] = [], seen: Set<String> = []
        for t in texts.reversed() {
            var run: [String] = [], first = true
            func close() { if !run.isEmpty { let s = run.joined(separator: " "); if s.count > 2, seen.insert(s.lowercased()).inserted { out.append(s) } }; run = [] }
            for raw in t.split(whereSeparator: { " \n\t".contains($0) }) {
                let w = raw.trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!?()[]“”\"'‘’*#-")), ends = raw.last.map { ".!?:;".contains($0) } ?? false
                let name = w.first?.isUppercase == true && w.contains(where: \.isLowercase) && (!first || w.dropFirst().contains(where: \.isUppercase))
                if name { run.append(w.replacingOccurrences(of: "’s", with: "").replacingOccurrences(of: "'s", with: "")) } else { close() }
                if ends || raw.hasSuffix(",") { close() }
                first = ends
            }
            close()
            if out.count >= limit { break }
        }
        return Array(out.prefix(limit))
    }
}
