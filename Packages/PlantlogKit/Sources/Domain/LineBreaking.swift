extension String {
    /// The same text for display, with line breaks inside a katakana word ruled out. iOS takes the start of a long
    /// name for a word of its own and breaks アダンソニア マダガスカリエンシス after マダ.
    /// Only for showing: the added word joiners would get in the way of searching or saving.
    public var keepingKatakanaWords: String {
        var result = ""
        var previousIsKatakana = false
        for character in self {
            let isKatakana = character.isKatakana
            if previousIsKatakana, isKatakana { result.append("\u{2060}") }
            result.append(character)
            previousIsKatakana = isKatakana
        }
        return result
    }
}

extension Character {
    /// Without ・, which separates words. Half-width letters count, with their sound marks.
    fileprivate var isKatakana: Bool {
        guard let value = unicodeScalars.first?.value else { return false }
        return (0x30A1 ... 0x30FA).contains(value) || (0x30FC ... 0x30FF).contains(value)
            || (0xFF66 ... 0xFF9F).contains(value)
    }
}
