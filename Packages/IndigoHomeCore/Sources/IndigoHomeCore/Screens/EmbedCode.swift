import Foundation

/// What is taken from the "embed" or iframe code a site offers for pasting (owner, 16 November 2026): the address of
/// its one iframe, and its width and height in points. **Pasted code is untrusted.** It is only read here, never kept
/// and never put on a page, so no script in it can run, and whatever isn't plainly an https address of a public site
/// is refused with the reason in words.
public struct EmbedCode: Equatable, Sendable {
    public let address: String
    public let width: Int?
    public let height: Int?
    let scripts: Int

    public struct Refusal: Error, Equatable, Sendable {
        public let words: String
    }

    /// What was taken, for the person who pasted it; `automatic` when it also changed how the widget is shown
    /// (`WebSource.take`).
    public func words(automatic: Bool) -> String {
        var text = "Taken from the code: the address"
        if let host = URL(string: WebSource.fill(address, latitude: 0, longitude: 0))?.host()?.lowercased() { text += ", on \(host)" }
        if let width, let height { text += ", and its size, \(width) by \(height) points" }
        text += ". Nothing else in it is used"
        if scripts > 0 { text += ", also not its \(scripts == 1 ? "script" : "\(scripts) scripts")" }
        text += "."
        if automatic { text += " Shown is now Automatic: a button that opens the page while the widget is smaller than that." }
        return text
    }

    static let longest = 20_000

    public static func read(_ pasted: String, houseHosts: [String]) -> Result<EmbedCode, Refusal> {
        func no(_ words: String) -> Result<EmbedCode, Refusal> { .failure(Refusal(words: words)) }
        let text = pasted.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return no("Paste the site\u{2019}s embed code first.") }
        guard text.unicodeScalars.count <= longest else { return no("Nothing was taken: that is too long for an embed code. Copy only the site\u{2019}s iframe code.") }
        guard let tags = tags(in: text) else {
            return no("Nothing was taken: the code is cut off or damaged. Copy all of it again, from <iframe to </iframe>.")
        }
        let frames = tags.filter { $0.name == "iframe" }
        let scripts = tags.filter { $0.name == "script" }.count
        guard let frame = frames.first else {
            return no(scripts > 0
                      ? "Nothing was taken: this code works with a script, and scripts in pasted code are never run. See whether the site also offers an iframe code, or type its page\u{2019}s address."
                      : "Nothing was taken: there is no iframe in this. Copy the site\u{2019}s embed code, or type its page\u{2019}s address instead.")
        }
        guard frames.count == 1 else {
            return no("Nothing was taken: there are \(frames.count) iframes in this code, and a widget shows one. Paste one of them.")
        }
        guard frame.values("srcdoc").isEmpty else {
            return no("Nothing was taken: this iframe carries a page of its own instead of an address.")
        }
        let sources = frame.values("src")
        guard sources.count == 1 else {
            return no("Nothing was taken: the iframe has \(sources.isEmpty ? "no address" : "more than one address").")
        }
        let address = decode(sources[0]).trimmingCharacters(in: .whitespacesAndNewlines)
        if let problem = problem(address, houseHosts: houseHosts) { return no("Nothing was taken: " + problem) }
        let width = points(frame.values("width").first), height = points(frame.values("height").first)
        let both = width != nil && height != nil
        return .success(EmbedCode(address: "https" + address.dropFirst(5), width: both ? width : nil,
                                  height: both ? height : nil, scripts: scripts))
    }

    // MARK: The address

    /// Why an address from pasted code isn't taken, or nil. Stricter than one typed by hand, which may be a camera at
    /// home: only a public site's name, and never the Indigo Mac, with or without its port.
    static func problem(_ address: String, houseHosts: [String]) -> String? {
        guard address.count <= 2000 else { return "its address is too long." }
        guard address.lowercased().hasPrefix("https://") else {
            return address.lowercased().hasPrefix("http://")
                ? "its address starts with http://, which isn\u{2019}t encrypted. Only https:// is taken."
                : "its address doesn\u{2019}t start with https://."
        }
        let odd = "its address has characters that don\u{2019}t belong in one."
        // Only plain printable characters: a browser drops or changes others, so the address it opens would not be
        // the one that was checked here.
        guard address.unicodeScalars.allSatisfy({ (0x21...0x7E).contains($0.value) && !"\\\"<>^`|".unicodeScalars.contains($0) }) else { return odd }
        let authority = String(address.dropFirst(8).prefix { !"/?#".contains($0) }).lowercased()
        guard !authority.contains("@") else { return "its address has a name or password in it." }
        let parts = authority.split(separator: ":", omittingEmptySubsequences: false)
        let publicOnly = "its address is a number or a name on a home network. Only a public site\u{2019}s name is taken."
        guard !authority.hasPrefix("[") else { return publicOnly }
        guard parts.count <= 2, parts.count == 1 || UInt16(parts[1]).map({ $0 > 0 }) == true else { return odd }
        var host = String(parts[0])
        guard !host.isEmpty, host.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "." }) else { return odd }
        if host.hasSuffix(".") { host.removeLast() }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.allSatisfy({ !$0.isEmpty && $0.count <= 63 }) else { return odd }
        let house = Set(houseHosts.map { $0.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")) })
        guard !house.contains(host), !ConnectionRule.isReflectorHost(host) else {
            return "its address is your Indigo Mac\u{2019}s. Pasted code may not open that."
        }
        // A browser reads a last part such as 1 or 0x7f as a number, and the whole name as a network address.
        let last = labels.last ?? ""
        guard labels.count > 1, last.first?.isLetter == true, !homeNames.contains(String(last)),
              !homeSites.contains(where: { host == $0 || host.hasSuffix("." + $0) }) else { return publicOnly }
        guard let url = URL(string: WebSource.fill(address, latitude: 0, longitude: 0)), url.scheme?.lowercased() == "https",
              url.user == nil, url.password == nil, url.host()?.lowercased() == String(parts[0]) else { return odd }
        return nil
    }

    /// Last parts of names that only mean something on a home or office network.
    private static let homeNames: Set<String> = ["local", "localhost", "localdomain", "lan", "home", "internal", "intranet",
                                                 "private", "corp", "arpa", "intra", "homenet", "localnet", "workgroup",
                                                 "domain", "test", "onion"]

    /// Public names made to lead to an address on the home network: a router's own, and services that answer any name
    /// with the address written in it. Only the well-known ones: any public name can be pointed at a home address.
    private static let homeSites = ["fritz.box", "localtest.me", "lvh.me", "nip.io", "sslip.io", "xip.io"]

    private static func points(_ text: String?) -> Int? {
        guard var text = text?.trimmingCharacters(in: .whitespaces).lowercased() else { return nil }
        if text.hasSuffix("px") { text.removeLast(2) }
        guard text.count <= 4, text.allSatisfy({ ("0"..."9").contains($0) }), let value = Int(text), value > 0 else { return nil }
        return value
    }

    // MARK: Reading the code

    private struct Tag {
        let name: String
        var attributes: [(name: String, value: String)] = []
        func values(_ wanted: String) -> [String] { attributes.filter { $0.name == wanted }.map(\.value) }
    }

    /// Elements whose content a browser reads as text, not as more elements: an iframe inside isn't one.
    private static let textOnly: Set<String> = ["script", "style", "textarea", "title", "noscript", "noembed", "noframes",
                                                "template", "xmp"]

    /// The opening tags with their attributes, or nil when a tag or a quote is never closed.
    private static func tags(in text: String) -> [Tag]? {
        let all = Array(text.unicodeScalars)
        var at = 0
        var found: [Tag] = []
        func isSpace(_ c: Unicode.Scalar) -> Bool { " \t\n\r\u{0C}".unicodeScalars.contains(c) }
        func isLetter(_ c: Unicode.Scalar) -> Bool { ("a"..."z").contains(c) || ("A"..."Z").contains(c) }
        func matches(_ word: String, _ start: Int) -> Bool {
            let word = Array(word.unicodeScalars)
            guard start + word.count <= all.count else { return false }
            return word.indices.allSatisfy { String(all[start + $0]).lowercased() == String(word[$0]) }
        }
        while at < all.count {
            guard all[at] == "<" else { at += 1; continue }
            if matches("<!--", at) {
                at += 4
                while at < all.count, !matches("-->", at) { at += 1 }
                guard at < all.count else { return nil }
                at += 3
                continue
            }
            guard at + 1 < all.count, isLetter(all[at + 1]) else {
                at += 1             // a closing tag, or a "<" in the text
                continue
            }
            at += 1
            var name = ""
            while at < all.count, !isSpace(all[at]), all[at] != "/", all[at] != ">" { name.unicodeScalars.append(all[at]); at += 1 }
            var tag = Tag(name: name.lowercased())
            while true {
                while at < all.count, isSpace(all[at]) || all[at] == "/" { at += 1 }
                guard at < all.count else { return nil }
                if all[at] == ">" { at += 1; break }
                var key = String(all[at])
                at += 1
                while at < all.count, !isSpace(all[at]), all[at] != "/", all[at] != ">", all[at] != "=" { key.unicodeScalars.append(all[at]); at += 1 }
                while at < all.count, isSpace(all[at]) { at += 1 }
                var value = ""
                if at < all.count, all[at] == "=" {
                    at += 1
                    while at < all.count, isSpace(all[at]) { at += 1 }
                    guard at < all.count else { return nil }
                    if all[at] == "\"" || all[at] == "'" {
                        let quote = all[at]
                        at += 1
                        while at < all.count, all[at] != quote { value.unicodeScalars.append(all[at]); at += 1 }
                        guard at < all.count else { return nil }
                        at += 1
                    } else {
                        while at < all.count, !isSpace(all[at]), all[at] != ">" { value.unicodeScalars.append(all[at]); at += 1 }
                    }
                }
                tag.attributes.append((key.lowercased(), value))
            }
            found.append(tag)
            if textOnly.contains(tag.name) {
                while at < all.count, !matches("</" + tag.name, at) { at += 1 }
            }
        }
        return found
    }

    /// The few character references an address is written with. Any other stays as it is, and is refused above if what
    /// it leaves isn't an address.
    private static func decode(_ text: String) -> String {
        var result = "", rest = Substring(text)
        while let start = rest.firstIndex(of: "&") {
            result += rest[..<start]
            rest = rest[start...]
            guard let end = rest.prefix(10).firstIndex(of: ";") else { result += "&"; rest = rest.dropFirst(); continue }
            let name = rest[rest.index(after: start)..<end].lowercased()
            var value = ["amp": "&", "quot": "\"", "apos": "'", "lt": "<", "gt": ">"][name]
            if value == nil, name.hasPrefix("#") {
                let number = name.hasPrefix("#x") ? UInt32(name.dropFirst(2), radix: 16) : UInt32(name.dropFirst())
                value = number.flatMap(Unicode.Scalar.init).map { String(Character($0)) }
            }
            if let value { result += value; rest = rest[rest.index(after: end)...] } else { result += "&"; rest = rest.dropFirst() }
        }
        return result + rest
    }
}

public extension ServerSettings {
    /// Every host this house's Indigo is reached at, where the API key may go.
    var indigoHosts: [String] {
        [ConnectionRule.parse(localHost)?.host, ConnectionRule.parse(vpnAddress)?.host,
         keyBinding?.localHost, keyBinding?.vpnHost].compactMap { $0 }
    }
}
