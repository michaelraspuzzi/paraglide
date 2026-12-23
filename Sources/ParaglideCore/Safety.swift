import Foundation

/// Where a key press would land: what has the keyboard, and what Return would set off.
public struct Focus: Equatable, Sendable {
    public var role = "", label = ""
    /// A search field, or the browser's own address bar.
    public var search = false
    /// It holds text, or something was typed on this page before.
    public var written = false
    /// The button a dialog presses on Return, whatever has the keyboard.
    public var defaultButton = ""
    /// The site around it, from the page's real address, not from its title.
    public var host = ""
    public init(role: String = "", label: String = "", search: Bool = false, written: Bool = false, defaultButton: String = "", host: String = "") {
        self.role = role; self.label = label; self.search = search; self.written = written; self.defaultButton = defaultButton; self.host = host
    }
}

extension Risk {
    public static let buttons: Set<String> = ["AXButton", "AXLink", "AXMenuItem", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXMenuButton", "AXTab", "AXMenuBarItem", "AXDisclosureTriangle"]
    static let browsers: Set<String> = ["com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.canary", "org.chromium.Chromium", "com.apple.Safari", "com.apple.SafariTechnologyPreview", "company.thebrowser.Browser",
                                        "company.thebrowser.dia", "org.mozilla.firefox", "org.mozilla.firefoxdeveloperedition", "com.microsoft.edgemac", "com.brave.Browser", "com.vivaldi.Vivaldi",
                                        "com.operasoftware.Opera", "com.openai.atlas", "ai.perplexity.comet", "app.zen-browser.zen", "com.duckduckgo.macos.browser", "com.kagi.kagimacOS"]
    public static func isBrowser(_ bundle: String?) -> Bool { bundle.map { browsers.contains($0) || $0.hasPrefix("com.google.Chrome.app.") } ?? false }

    // MARK: Words

    /// Buttons that say more than "Send" and still cannot be taken back.
    static let more = ["merge pull request", "confirm merge", "squash and merge", "rebase and merge", "deploy", "approve", "bid", "withdraw", "make public", "go live", "apply now", "register",
                       "sign up", "rsvp", "sell", "trade", "refund", "revoke", "deactivate", "wipe", "clear all", "cancel subscription", "cancel order", "cancel plan", "close account",
                       "move to trash", "move to bin", "agree"]
    /// Risky only when it is all the button says: "Schedule", not "Schedule view"; "Merge", not "Merge cells".
    static let alone: Set<String> = ["merge", "schedule", "connect", "sign", "block", "wire", "vote"]
    static let send = ["enviar", "envoyer", "senden", "absenden", "invia", "verzenden", "versturen", "publicar", "publier", "veröffentlichen", "pubblica", "plaatsen", "отправить", "опубликовать", "responder", "répondre", "antworten"]
    static let buy = ["comprar", "pagar", "acheter", "payer", "kaufen", "bezahlen", "bestellen", "acquista", "compra", "paga", "kopen", "betalen", "купить", "оплатить"]
    static let erase = ["eliminar", "borrar", "supprimer", "effacer", "löschen", "entfernen", "elimina", "cancella", "excluir", "apagar", "verwijderen", "удалить"]
    static let agree = ["confirmar", "aceptar", "aceitar", "confirmer", "valider", "accepter", "bestätigen", "akzeptieren", "conferma", "accetta", "bevestigen", "подтвердить", "compartir", "partager", "teilen", "condividi", "delen"]
    /// Written without spaces, so found anywhere in the label.
    static let sendCJK = ["发送", "發送", "发布", "發布", "提交", "送信", "投稿", "公開", "보내기", "전송", "게시", "제출"]
    static let buyCJK = ["购买", "購買", "支付", "付款", "下单", "購入", "支払", "注文", "구매", "결제", "주문"]
    static let eraseCJK = ["删除", "刪除", "削除", "삭제"]
    static let agreeCJK = ["确认", "確認", "确定", "確定", "同意", "승인", "확인", "동의"]
    static let foreign = Set((send + buy + erase + agree).map(plain)), foreignCJK = (sendCJK + buyCJK + eraseCJK + agreeCJK).map(plain)

    /// Lower case, no accents, no wide letters, and none of the invisible characters that split "Se·nd" in two.
    static func plain(_ s: String) -> String {
        let seen = String(String.UnicodeScalarView(s.unicodeScalars.filter { $0.properties.generalCategory != .format }))
        return seen.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    static func other(_ label: String, _ tokens: [String]) -> String? {
        if let w = tokens.first(where: foreign.contains) ?? foreignCJK.first(where: label.contains) { return w }
        let bare = tokens.filter { !Names.filler.contains($0) && $0 != "now" }
        return bare.count == 1 && alone.contains(bare[0]) ? bare[0] : nil
    }

    // MARK: Keys

    /// Return in these pages writes a new line or goes to the next cell.
    static let papers = ["docs.google.com", "sheets.google.com", "slides.google.com", "excalidraw.com", "figma.com", "notion.so", "notion.com", "miro.com", "canva.com", "officeapps.live.com", "office.com"]
    static let messages: Set<String> = ["message", "messages", "comment", "comments", "reply", "chat", "dm", "tweet", "post"]
    static let finding: Set<String> = ["search", "find", "filter", "address", "url", "website", "query"]
    static func within(_ host: String, _ site: String) -> Bool { host == site || host.hasSuffix("." + site) }

    /// Space and Return press things too: the focused button, a dialog's default button, or a web page's Send.
    static func lands(_ mods: Set<String>, _ keys: [String], bundle: String?, _ f: Focus) -> String? {
        let enter = keys.contains("return"), space = keys.contains("space") && mods.isDisjoint(with: ["cmd", "ctrl", "alt"])
        guard enter || space else { return nil }
        let web = isBrowser(bundle)
        if buttons.contains(f.role) {
            if f.label.isEmpty { if f.written { return "send with a button that has no name" } }
            else if click(f.label, drafted: f.written, button: true) != nil { return "press “\(f.label)”" }
            if web || space { return nil }
        }
        guard enter, mods.isEmpty else { return nil }
        if f.role != "AXTextArea", !f.defaultButton.isEmpty, click(f.defaultButton, drafted: f.written, button: true) != nil { return "press “\(f.defaultButton)”" }
        guard web, f.written, !f.search else { return nil }
        let label = Set(Names.words(f.label)), chatty = !label.isDisjoint(with: messages)
        if !chatty, papers.contains(where: { within(f.host, $0) }) || !label.isDisjoint(with: finding) { return nil }
        switch f.role {
        case "AXComboBox": return chatty ? "send this message" : nil      // Return picks from the list
        case "AXTextField": return f.label.isEmpty ? "send this" : "send what is in “\(f.label)”"
        case "AXTextArea", "": return "send this message"                // no answer from the page counts as a message
        default: return nil
        }
    }

    /// Typed text, cut where the keyboard may have moved: after each tab, and before each new line.
    public static func pieces(_ s: String) -> [String] {
        var out: [String] = [], cur = ""
        for c in s {
            if c == "\n", !cur.isEmpty { out.append(cur); cur = "" }
            cur.append(c)
            if c == "\t" { out.append(cur); cur = "" }
        }
        return cur.isEmpty ? out : out + [cur]
    }

    // MARK: Web addresses

    /// Where an address tells nobody but the site itself. Exact names: anyone can have a page under sites.google.com.
    static let known: Set<String> = ["google.com", "mail.google.com", "calendar.google.com", "drive.google.com", "docs.google.com", "sheets.google.com", "slides.google.com", "maps.google.com", "meet.google.com",
                                     "news.google.com", "contacts.google.com", "photos.google.com", "gmail.com", "youtube.com", "duckduckgo.com", "bing.com", "en.wikipedia.org", "wikipedia.org", "github.com",
                                     "amazon.com", "apple.com", "maps.apple.com", "icloud.com", "linkedin.com", "x.com", "twitter.com", "instagram.com", "facebook.com", "reddit.com", "notion.so", "notion.com",
                                     "app.notion.com", "slack.com", "app.slack.com", "web.whatsapp.com", "figma.com", "excalidraw.com", "claude.ai", "chatgpt.com", "substack.com", "lu.ma", "luma.com", "zoom.us",
                                     "netflix.com", "open.spotify.com", "stackoverflow.com", "nytimes.com", "localhost", "127.0.0.1"]
    static let hops: Set<String> = ["url", "redirect", "redir", "l.php", "amp", "away"]

    public struct Site: Equatable, Sendable { public var host: String; public var carries: Bool }

    /// An address can carry what is on the screen to whoever owns it. Known sites and ones the user named are fine; the rest is asked about.
    /// `said` is the user's own words, `agreed` the sites they said yes to in this task.
    public static func web(_ raw: String, said: String, agreed: Set<String> = []) -> Site? {
        let t = raw.trimmingCharacters(in: CharacterSet(charactersIn: " \"'\n\t")), low = t.lowercased()
        let full = low.hasPrefix("http://") || low.hasPrefix("https://")
        // javascript:, file: and the like run or read things, with or without a dot or a space in them.
        if !full, let colon = low.firstIndex(of: ":"), low[colon...].hasPrefix("://") || ["javascript", "data", "file", "blob", "view-source", "chrome", "about", "ftp", "http", "https"].contains(String(low[..<colon])) { return Site(host: String(t.prefix(60)), carries: true) }
        // A browser goes to "site.com/?a=b c" too, space and all.
        let first = t.prefix { !$0.isWhitespace }, start = first.prefix { !"/?#:".contains($0) }
        let spaced = t.contains(" ") && first.count > start.count && start.contains(".") && (start.split(separator: ".").last ?? "").contains(where: \.isLetter)
        guard full || spaced || (!t.contains(" ") && (t.contains(".") || low.hasPrefix("localhost"))) else { return nil }      // words to search for
        guard let u = URLComponents(string: (full ? t : "https://" + t).replacingOccurrences(of: " ", with: "%20")), var host = u.host?.lowercased(), !host.isEmpty else { return Site(host: String(t.prefix(60)), carries: true) }
        if host.hasSuffix(".") { host.removeLast() }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        let query = u.query ?? "", rest = u.path + query + (u.fragment ?? "")
        let carries = !query.isEmpty || !(u.fragment ?? "").isEmpty || u.path.count > 80
        if u.user != nil || u.password != nil { return Site(host: host, carries: true) }
        // Known, unless it only passes the visitor on, or files a form with somebody else.
        let passes = rest.contains("://") || hops.contains(u.path.split(separator: "/").first.map { $0.lowercased() } ?? "") || (host == "docs.google.com" && low.contains("formresponse"))
        if known.contains(host) { return passes ? Site(host: host, carries: true) : nil }
        if named(host, in: said) || (agreed.contains(host) && !carries) { return nil }
        return Site(host: host, carries: carries)
    }
    /// "check example.com/jobs" names example.com and everything under it; "go to stripe" names stripe.com.
    static func named(_ host: String, in said: String) -> Bool {
        let words = said.lowercased().split(whereSeparator: { $0.isWhitespace || "\"'“”‘’()<>,;".contains($0) })
        for w in words {
            var d = String(w); for p in ["https://", "http://", "www."] where d.hasPrefix(p) { d.removeFirst(p.count) }
            d = String(d.prefix { !"/?#:".contains($0) }).trimmingCharacters(in: CharacterSet(charactersIn: ".!"))
            if d.contains("."), within(host, d) { return true }
            if !d.isEmpty, host == d + ".com" { return true }
        }
        return false
    }
}

extension Guarded {
    /// Editors and agents with a terminal inside: typing there can run anything, too.
    static let shells: Set<String> = ["com.microsoft.VSCode", "com.microsoft.VSCodeInsiders", "com.vscodium", "com.todesktop.230313mzl4w4u92", "com.exafunction.windsurf", "com.google.antigravity", "dev.zed.Zed",
                                      "com.apple.dt.Xcode", "com.sublimetext.4", "com.panic.Nova", "org.alacritty", "com.github.wez.wezterm", "co.zeit.hyper", "org.tabby", "com.raphaelamorim.rio",
                                      "com.anthropic.claudefordesktop", "com.openai.codex", "com.runningwithcrayons.Alfred", "com.raycast.macos"]
    public static func asks(_ bundle: String) -> Bool { ask.contains(bundle) || shells.contains(bundle) || bundle.hasPrefix("com.jetbrains.") }
}
