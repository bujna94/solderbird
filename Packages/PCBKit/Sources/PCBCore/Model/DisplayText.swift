/// Library text made fit to show people.
public enum DisplayText {
    /// A pin name with KiCad's markup rendered: `~{RESET}` gets a bar over
    /// it (active low), `IO_{1}` and `x^{2}` lose their braces.
    public static func pinName(_ name: String) -> String {
        guard name != "~" else { return "" }
        guard name.contains("{") else { return name }
        var result = ""
        var index = name.startIndex
        while index < name.endIndex {
            let rest = name[index...]
            if let marker = ["~{", "_{", "^{"].first(where: rest.hasPrefix),
               let close = rest.firstIndex(of: "}") {
                let inner = rest[rest.index(rest.startIndex, offsetBy: 2)..<close]
                // A combining overline after each character draws the bar.
                result += marker == "~{" ? inner.map { "\($0)\u{0305}" }.joined() : String(inner)
                index = name.index(after: close)
            } else {
                result.append(name[index])
                index = name.index(after: index)
            }
        }
        return result
    }

    /// A description without the web links library entries carry.
    public static func summary(_ text: String) -> String {
        let words = text.split(separator: " ").map { word in
            guard word.hasPrefix("http://") || word.hasPrefix("https://") || word.hasPrefix("www.") else { return String(word) }
            // A link that closed a bracket leaves the bracket.
            return String(word.reversed().prefix { $0 == ")" || $0 == "]" })
        }
        var summary = words.filter { !$0.isEmpty }.joined(separator: " ")
        for (loose, tight) in [(", )", ")"), (" )", ")"), (", ]", "]"), (" ]", "]")] {
            summary = summary.replacingOccurrences(of: loose, with: tight)
        }
        return summary.trimmingCharacters(in: CharacterSet(charactersIn: " ,;"))
    }
}
