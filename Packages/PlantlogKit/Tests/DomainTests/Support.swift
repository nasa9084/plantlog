import Foundation
import Testing
@testable import Domain

/// Files under Tests/DomainTests/Fixtures.
///
/// `records/` is a copy of plants-data's tools/plantctl/testdata/valid, and
/// `canonical/*.expected.json` were written by plantctl's Canonical, so these
/// tests check that the app reads and writes exactly what plantctl accepts.
enum Fixtures {
    static let root: URL = Bundle.module.url(forResource: "Fixtures", withExtension: nil)!

    static func bytes(_ relativePath: String) throws -> [UInt8] {
        Array(try Data(contentsOf: root.appending(path: relativePath)))
    }

    /// Slash-separated paths, relative to `directory`, of the `.json` files in it.
    static func jsonFiles(in directory: String) -> [String] {
        let base = root.appending(path: directory).path(percentEncoded: false)
        guard let walker = FileManager.default.enumerator(atPath: base) else { return [] }
        return walker.compactMap { $0 as? String }.filter { $0.hasSuffix(".json") }.sorted()
    }
}

func ulid(_ text: String) -> ULID {
    guard let id = ULID(rawValue: text) else { fatalError("bad ULID in test: \(text)") }
    return id
}

func day(_ text: String) -> LocalDate {
    guard let date = LocalDate(rawValue: text) else { fatalError("bad date in test: \(text)") }
    return date
}

func bytes(_ text: String) -> [UInt8] {
    Array(text.utf8)
}

/// Compares byte for byte (String equality would hide Unicode normalization
/// differences) but prints both sides as text on failure.
func expectBytes(_ actual: [UInt8], _ expected: [UInt8], sourceLocation: SourceLocation = #_sourceLocation) {
    #expect(
        actual == expected,
        "got:\n\(String(decoding: actual, as: UTF8.self))\nwant:\n\(String(decoding: expected, as: UTF8.self))",
        sourceLocation: sourceLocation
    )
}

/// A deterministic random source for ULID tests (SplitMix64).
struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// Always returns the same word, to check which random bits end up where.
struct ConstantGenerator: RandomNumberGenerator {
    let value: UInt64

    mutating func next() -> UInt64 { value }
}
