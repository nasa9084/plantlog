import Domain
import Foundation

/// The message of a commit the app makes: a Japanese summary of the changes,
/// then trailers naming the device and the push.
public struct CommitMessage: Sendable, Equatable {
    public var headline: String
    public var body: String

    public init(headline: String, body: String) {
        self.headline = headline
        self.body = body
    }

    static let deviceTrailer = "Plantlog-Device"
    static let pushTrailer = "Plantlog-Push"

    /// For example `施肥 2件、植物の編集 1件`. The push id lets the app find
    /// the commit again when the reply to the push was lost.
    public static func summarizing(_ changes: [Change], device: String, pushID: String) -> CommitMessage {
        var counts: [(label: String, count: Int)] = []
        for change in changes {
            let label = label(for: change)
            if let index = counts.firstIndex(where: { $0.label == label }) {
                counts[index].count += 1
            } else {
                counts.append((label, 1))
            }
        }
        let parts = counts.map { "\($0.label) \($0.count)件" }
        var headline = parts.prefix(3).joined(separator: "、")
        if parts.count > 3 {
            headline += "ほか"
        }
        if headline.isEmpty {
            headline = "記録の更新"
        }
        return CommitMessage(
            headline: headline,
            body: "\(deviceTrailer): \(device)\n\(pushTrailer): \(pushID)"
        )
    }

    /// The push id in a commit message made by ``summarizing(_:device:pushID:)``.
    public static func pushID(in message: String) -> String? {
        let prefix = pushTrailer + ": "
        for line in message.split(separator: "\n") where line.hasPrefix(prefix) {
            return String(line.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
        }
        return nil
    }

    static func label(for change: Change) -> String {
        switch change {
        case .create(.event(let event)):
            switch event.type {
            case .fertilize: "施肥"
            case .pesticide: "薬剤散布"
            case .repot: "植替え"
            case .status: "状態変化"
            case .observe: "観察"
            case .water: "水やり"
            case .note: "メモ"
            default: "記録"
            }
        case .create(let record):
            "\(noun(record.kind))の追加"
        case .update(let ref, _):
            "\(noun(ref.kind))の編集"
        case .delete(let ref, _):
            "\(noun(ref.kind))の削除"
        case .attachPhotos:
            "写真の紐づけ"
        }
    }

    private static func noun(_ kind: RecordKind) -> String {
        switch kind {
        case .plant: "植物"
        case .event: "記録"
        case .material: "資材"
        case .vendor: "購入場所"
        case .fair: "即売会"
        }
    }
}
