import Domain
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import GitHubSync
import Store
import Synchronization
import Testing

func ulid(_ text: String) -> ULID {
    guard let id = ULID(rawValue: text) else { fatalError("bad ULID \(text)") }
    return id
}

func day(_ text: String) -> LocalDate {
    guard let date = LocalDate(rawValue: text) else { fatalError("bad date \(text)") }
    return date
}

/// A small repository that plantctl accepts.
enum Sample {
    static let vendor = Vendor(id: ulid("01JT0K88W0EKPV9K80M65YA3B1"), name: "サンプル園芸店", kind: .store)
    static let plantA = Plant(
        id: ulid("01JT0PP4G05MPBXCF2XB0M392T"), name: "モンステラ", label: "P-001", genus: "Monstera",
        acquisition: Acquisition(date: day("2025-04-29"), method: .purchase, vendorId: vendor.id, price: Money(amount: 1000)),
        tags: ["アロイド"]
    )
    static let plantB = Plant(
        id: ulid("01KR8N8N80W0T72VDHMKJT146H"), name: "ステファニア", label: "P-002", genus: "Stephania", tags: ["塊根"]
    )
    static let fertilizer = Material(id: ulid("01KQHPHXG0V8C9XA0E5SS6X5RQ"), kind: .fertilizer, name: "液肥")
    static let pesticide = Material(
        id: ulid("01KQHPV2F0Q7FC8RJ8BGNJX3HP"), kind: .pesticide, name: "殺ダニ剤",
        ingredients: [Ingredient(name: "成分X", racCode: "UN", totalUseLimit: 5)]
    )
    static let fertilize = Event(
        id: ulid("01KT05YX60672V5YVA7AEFBATQ"), type: .fertilize, date: day("2026-06-01"),
        plantIds: [plantA.id, plantB.id], applications: [Application(materialId: fertilizer.id, dilution: 1000)]
    )

    static let records: [Domain.Record] = [
        .vendor(vendor), .plant(plantA), .plant(plantB), .material(fertilizer), .material(pesticide), .event(fertilize),
    ]

    static var files: [String: [UInt8]] {
        Dictionary(uniqueKeysWithValues: records.map { ($0.path, $0.encoded()) })
    }
}

/// An in-memory branch that behaves like GitHub's: optimistic commits with an
/// expected head, ETags on the ref, and knobs to fail on purpose.
final class FakeGitHub: GitHubRemote {
    struct State {
        var head: String
        var files: [String: [UInt8]]
        var snapshots: [String: [String: [UInt8]]] = [:]
        var blobs: [String: [UInt8]] = [:]
        var history: [CommitSummary] = []
        var commitCount = 0

        var headRequests = 0
        var fileListings = 0
        var blobRequests = 0

        /// Every call fails as if the phone were in airplane mode.
        var offline = false
        /// The next commit request fails with this error without committing.
        var failNextCommit: GitHubError?
        /// The next commit lands, but its reply is lost.
        var loseNextReply = false
        /// Commits from the Mac that land just before the next commit
        /// requests (one per request), so those requests find the branch moved.
        var macCommitsBeforeCommits: [(message: String, edit: @Sendable (inout [String: [UInt8]]) -> Void)] = []
        /// Like `macCommitsBeforeCommits`, but before every commit request.
        var macCommitBeforeEveryCommit: (@Sendable (inout [String: [UInt8]]) -> Void)?
    }

    let state: Mutex<State>

    init(files: [String: [UInt8]] = Sample.files) {
        var state = State(head: "", files: [:])
        Self.apply(&state, message: "Initial scaffold") { $0 = files }
        self.state = Mutex(state)
    }

    var head: String { state.withLock { $0.head } }
    var files: [String: [UInt8]] { state.withLock { $0.files } }
    var history: [CommitSummary] { state.withLock { $0.history } }

    func update(_ change: (inout State) -> Void) {
        state.withLock { change(&$0) }
    }

    /// A commit made elsewhere, such as a hand edit on the Mac.
    func macCommit(_ message: String = "Macで編集", edit: (inout [String: [UInt8]]) -> Void) {
        state.withLock { Self.apply(&$0, message: message, edit: edit) }
    }

    private static func apply(_ state: inout State, message: String, edit: (inout [String: [UInt8]]) -> Void) {
        edit(&state.files)
        state.commitCount += 1
        let oid = GitBlob.id(of: Array("commit \(state.commitCount) \(message)".utf8))
        for contents in state.files.values {
            state.blobs[GitBlob.id(of: contents)] = contents
        }
        state.snapshots[oid] = state.files
        state.head = oid
        state.history.insert(CommitSummary(oid: oid, message: message), at: 0)
    }

    func head(ifNoneMatch etag: String?) async throws -> HeadResponse {
        try state.withLock { state in
            guard !state.offline else { throw GitHubError.network("offline") }
            state.headRequests += 1
            let current = "\"\(state.head)\""
            return etag == current ? .notModified : .head(commit: state.head, etag: current)
        }
    }

    func files(commit: String) async throws -> [TreeEntry] {
        try state.withLock { state in
            guard !state.offline else { throw GitHubError.network("offline") }
            guard let snapshot = state.snapshots[commit] else { throw GitHubError.notFound }
            state.fileListings += 1
            return snapshot.map { TreeEntry(path: $0.key, sha: GitBlob.id(of: $0.value)) }
                + [TreeEntry(path: "README.md", sha: GitBlob.id(of: Array("# plants-data\n".utf8)))]
        }
    }

    func blobs(_ shas: [String]) async throws -> [String: [UInt8]] {
        try state.withLock { state in
            guard !state.offline else { throw GitHubError.network("offline") }
            state.blobRequests += 1
            var found: [String: [UInt8]] = [:]
            for sha in shas {
                guard let contents = state.blobs[sha] else { throw GitHubError.notFound }
                found[sha] = contents
            }
            return found
        }
    }

    func commit(_ changes: [String: FileChange], message: CommitMessage, expectedHead: String) async throws -> String {
        try state.withLock { state in
            guard !state.offline else { throw GitHubError.network("offline") }
            if !state.macCommitsBeforeCommits.isEmpty {
                let mac = state.macCommitsBeforeCommits.removeFirst()
                Self.apply(&state, message: mac.message, edit: mac.edit)
            }
            if let edit = state.macCommitBeforeEveryCommit {
                Self.apply(&state, message: "Macで編集", edit: edit)
            }
            if let failure = state.failNextCommit {
                state.failNextCommit = nil
                throw failure
            }
            guard expectedHead == state.head else { throw GitHubError.staleHead }
            Self.apply(&state, message: message.headline + "\n\n" + message.body) { files in
                for (path, change) in changes {
                    switch change {
                    case .write(let bytes): files[path] = bytes
                    case .delete: files[path] = nil
                    }
                }
            }
            if state.loseNextReply {
                state.loseNextReply = false
                throw GitHubError.network("The network connection was lost.")
            }
            return state.head
        }
    }

    func recentCommits(limit: Int) async throws -> [CommitSummary] {
        try state.withLock { state in
            guard !state.offline else { throw GitHubError.network("offline") }
            return Array(state.history.prefix(limit))
        }
    }
}

/// Answers HTTP requests from a closure and keeps what was sent.
final class ScriptedTransport: HTTPTransport {
    typealias Reply = (status: Int, headers: [String: String], body: Data)

    private let handler: @Sendable (URLRequest) throws -> Reply
    private let sent = Mutex<[URLRequest]>([])

    init(_ handler: @escaping @Sendable (URLRequest) throws -> Reply) {
        self.handler = handler
    }

    var requests: [URLRequest] { sent.withLock { $0 } }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        sent.withLock { $0.append(request) }
        let reply = try handler(request)
        let response = HTTPURLResponse(
            url: request.url!, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: reply.headers
        )!
        return (reply.body, response)
    }
}

func json(_ text: String) -> Data {
    Data(text.utf8)
}

/// The JSON body of a GraphQL request.
func graphQLBody(_ request: URLRequest) throws -> [String: Any] {
    let body = try #require(request.httpBody)
    return try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
}
