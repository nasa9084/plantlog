import Foundation

/// Text matching for the search field: letter case, full or half width, and
/// hiragana or katakana make no difference.
public enum SearchText {
    public static func normalize(_ text: String) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in text.precomposedStringWithCompatibilityMapping.lowercased().unicodeScalars {
            // Hiragana ぁ...ゖ to katakana, 0x60 above
            if (0x3041 ... 0x3096).contains(scalar.value), let katakana = Unicode.Scalar(scalar.value + 0x60) {
                scalars.append(katakana)
            } else {
                scalars.append(scalar)
            }
        }
        return String(scalars)
    }

    /// Whether every word of `query` is in `key`, which is already normalized.
    public static func matches(_ key: String, query: String) -> Bool {
        normalize(query).split(whereSeparator: \.isWhitespace).allSatisfy { key.contains($0) }
    }
}
