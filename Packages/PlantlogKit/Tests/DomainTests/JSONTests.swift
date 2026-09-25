import Testing
@testable import Domain

/// JSON text for a string literal: `pattern` wrapped in quotes, with every `%`
/// replaced by a backslash and `u`. Unicode escapes are spelled this way so
/// that they reach the parser as text and are never turned into characters
/// while this file is being edited.
func jsonString(_ pattern: String) -> [UInt8] {
    bytes("\"" + pattern.replacing("%", with: "\\" + "u") + "\"")
}

@Suite struct CanonicalJSONTests {
    static let cases = Fixtures.jsonFiles(in: "canonical")
        .filter { $0.hasSuffix(".input.json") }
        .map { String($0.dropLast(".input.json".count)) }

    @Test func hasGoldenFiles() {
        #expect(Self.cases.count == 8)
    }

    /// The golden files were written by plantctl (Go encoding/json).
    @Test(arguments: cases)
    func matchesPlantctl(_ name: String) throws {
        let input = try Fixtures.bytes("canonical/\(name).input.json")
        let expected = try Fixtures.bytes("canonical/\(name).expected.json")
        expectBytes(try CanonicalJSON.canonicalize(input), expected)
    }

    @Test(arguments: cases)
    func isStable(_ name: String) throws {
        let expected = try Fixtures.bytes("canonical/\(name).expected.json")
        expectBytes(try CanonicalJSON.canonicalize(expected), expected)
    }

    @Test func encodesScalarsAtTopLevel() {
        expectBytes(CanonicalJSON.encode(.string("a")), bytes("\"a\"\n"))
        expectBytes(CanonicalJSON.encode(.null), bytes("null\n"))
        expectBytes(CanonicalJSON.encode(.object([:])), bytes("{}\n"))
    }

    @Test func escapesSeparatorsAndControlCharacters() {
        let s = "a\u{2028}b\u{2029}c\u{1B}d\u{7F}e<>&/"
        let expected = jsonString("a%2028b%2029c%001bd\u{7F}e<>&/") + [0x0A]
        expectBytes(CanonicalJSON.encode(.string(s)), expected)
    }
}

@Suite struct JSONParserTests {
    struct Invalid: Sendable, CustomTestStringConvertible {
        let text: [UInt8]
        let offset: Int
        var testDescription: String { String(decoding: text, as: UTF8.self) }

        init(_ text: String, offset: Int) {
            self.text = bytes(text)
            self.offset = offset
        }

        init(escaped pattern: String, offset: Int) {
            text = jsonString(pattern)
            self.offset = offset
        }
    }

    @Test(arguments: [
        Invalid("", offset: 0),
        Invalid("{", offset: 1),
        Invalid("[", offset: 1),
        Invalid(#"{"a":1,"a":2}"#, offset: 7),
        Invalid(#"{"a":1} x"#, offset: 8),
        Invalid("truex", offset: 4),
        Invalid("[1,]", offset: 3),
        Invalid(#"{"a":1,}"#, offset: 7),
        Invalid(#"{"a" 1}"#, offset: 5),
        Invalid(#"{"a":1 "b":2}"#, offset: 7),
        Invalid("[1 2]", offset: 3),
        Invalid("{1:2}", offset: 1),
        Invalid("01", offset: 0),
        Invalid("1.", offset: 0),
        Invalid(".5", offset: 0),
        Invalid("+1", offset: 0),
        Invalid("-", offset: 0),
        Invalid("1e", offset: 0),
        Invalid("NaN", offset: 0),
        Invalid("tru", offset: 0),
        Invalid("nul", offset: 0),
        Invalid(#""abc"#, offset: 4),
        Invalid(#""a\x""#, offset: 3),
        Invalid(escaped: "%12", offset: 3),
        Invalid(escaped: "%12G4", offset: 5),
        Invalid("\"a\tb\"", offset: 2),
        Invalid("\u{FEFF}{}", offset: 0),
    ])
    func rejects(_ c: Invalid) {
        let error = #expect(throws: JSONParseError.self) { try JSONParser.parse(c.text) }
        #expect(error?.offset == c.offset, "\(String(describing: error))")
    }

    @Test(arguments: [
        [0x22, 0x61, 0xFF, 0x22], // not UTF-8 at all
        [0x22, 0xC0, 0xAF, 0x22], // overlong "/"
        [0x22, 0xED, 0xA0, 0x80, 0x22], // a surrogate encoded directly
        [0x22, 0xE3, 0x81, 0x22], // truncated sequence
    ] as [[UInt8]])
    func rejectsInvalidUTF8(_ input: [UInt8]) {
        let error = #expect(throws: JSONParseError.self) { try JSONParser.parse(input) }
        #expect(error?.offset == 0)
    }

    @Test func limitsNesting() {
        let deep = [UInt8](repeating: UInt8(ascii: "["), count: 600) + [UInt8](repeating: UInt8(ascii: "]"), count: 600)
        #expect(throws: JSONParseError.self) { try JSONParser.parse(deep) }
        let fine = [UInt8](repeating: UInt8(ascii: "["), count: 100) + [UInt8](repeating: UInt8(ascii: "]"), count: 100)
        #expect(throws: Never.self) { try JSONParser.parse(fine) }
    }

    @Test func readsStructure() throws {
        let value = try JSONParser.parse(bytes(#" { "a" : [ 1 , true , null , "x" ] , "b" : { } } "#))
        #expect(value == .object([
            "a": .array([.number(JSONNumber(1)), .bool(true), .null, .string("x")]),
            "b": .object([:]),
        ]))
    }

    @Test func keepsNumberLiterals() throws {
        let value = try JSONParser.parse(bytes("[1.50, -0, 1E+3, 12345678901234567890123]"))
        #expect(value == .array(["1.50", "-0", "1E+3", "12345678901234567890123"].map { .number(JSONNumber(literal: $0)!) }))
    }

    @Test func decodesEscapes() throws {
        let value = try JSONParser.parse(jsonString(#"q\" b\\ s\/ \b\f\n\r\t %00e9 %3042"#))
        #expect(value == .string("q\" b\\ s/ \u{08}\u{0C}\n\r\t \u{E9} \u{3042}"))
    }

    /// Surrogate escapes are decoded like encoding/json: pairs become one
    /// character and anything unpaired becomes U+FFFD.
    @Test(arguments: [
        ("%d83c%df31", "\u{1F331}"),
        ("%D83C%DF31", "\u{1F331}"),
        ("%d800%0041", "\u{FFFD}A"),
        ("%dc00x", "\u{FFFD}x"),
        ("x%d800", "x\u{FFFD}"),
        ("%d800%d800%dc00", "\u{FFFD}\u{10000}"),
    ])
    func decodesSurrogates(_ pattern: String, _ expected: String) throws {
        let value = try JSONParser.parse(jsonString(pattern))
        guard case .string(let s) = value else {
            Issue.record("not a string: \(value)")
            return
        }
        #expect(Array(s.unicodeScalars) == Array(expected.unicodeScalars))
    }

    @Test func keepsNonASCIIAsIs() throws {
        // A decomposed é must not be normalized to the precomposed form.
        let decomposed = "e\u{301}"
        let value = try JSONParser.parse(bytes("\"\(decomposed)\""))
        guard case .string(let s) = value else {
            Issue.record("not a string")
            return
        }
        #expect(Array(s.utf8) == Array(decomposed.utf8))
        expectBytes(CanonicalJSON.encode(value), bytes("\"\(decomposed)\"\n"))
    }
}

@Suite struct JSONNumberTests {
    @Test(arguments: ["0", "-0", "1.50", "1e3", "1E+3", "-1.25e-7", "123456789012345678901234567890"])
    func acceptsJSONNumbers(_ literal: String) {
        #expect(JSONNumber(literal: literal)?.literal == literal)
    }

    @Test(arguments: ["", " 1", "1 ", "01", "1.", ".5", "+1", "-", "1e", "1e+", "0x10", "NaN", "Infinity", "1_000"])
    func rejectsOtherText(_ literal: String) {
        #expect(JSONNumber(literal: literal) == nil)
    }

    @Test func intValue() {
        #expect(JSONNumber(literal: "1000")?.intValue == 1000)
        #expect(JSONNumber(literal: "1e3")?.intValue == 1000)
        #expect(JSONNumber(literal: "2.0")?.intValue == 2)
        #expect(JSONNumber(literal: "-0")?.intValue == 0)
        #expect(JSONNumber(literal: "1.5")?.intValue == nil)
        #expect(JSONNumber(literal: "123456789012345678901234567890")?.intValue == nil)
    }

    @Test func writesDoublesWithoutNeedlessFraction() {
        #expect(JSONNumber(500.0).literal == "500")
        #expect(JSONNumber(1.5).literal == "1.5")
        #expect(JSONNumber(0.1).literal == "0.1")
        #expect(JSONNumber(-2.0).literal == "-2")
        for n in [500.0, 1.5, 0.1, -2.0, 1e20, 1e-7] {
            #expect(JSONNumber(literal: JSONNumber(n).literal) != nil, "\(n) is not written as a JSON number")
        }
    }
}
