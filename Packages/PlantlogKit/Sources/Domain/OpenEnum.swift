/// A string-backed enum that also keeps values this version does not know, so
/// a record written by a newer version of the app survives an older one.
public protocol OpenEnum: RawRepresentable, Codable, Hashable, Sendable, CustomStringConvertible, Identifiable
where RawValue == String {
    init(rawValue: String)
    /// The values this version knows, in the order menus show them.
    static var known: [Self] { get }
    /// The name shown on screen.
    var title: String { get }
}

extension OpenEnum {
    public var description: String { rawValue }
    public var id: String { rawValue }
}
