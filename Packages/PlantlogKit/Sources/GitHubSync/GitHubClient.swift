import Domain
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Synchronization

/// Sends HTTP requests. ``URLSessionTransport`` is the real one.
public protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

public struct URLSessionTransport: HTTPTransport {
    private let session: URLSession

    public init() {
        let configuration = URLSessionConfiguration.ephemeral
        // The client sends its own If-None-Match; a cache would turn 304s into 200s.
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 30
        session = URLSession(configuration: configuration)
    }

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        return (data, http)
    }
}

/// One branch of the data repository through GitHub's REST and GraphQL APIs,
/// with a fine-grained personal access token (Contents: read and write).
///
/// Reads use REST: the ref with If-None-Match, then the commit's tree in one
/// recursive listing. File contents come through GraphQL, up to 100 blobs
/// per query. Commits use GraphQL's createCommitOnBranch, which writes many
/// files at once and fails when the branch is not at the expected head.
public final class GitHubClient: GitHubRemote {
    public let owner: String
    public let repository: String
    public let branch: String
    private let token: String
    private let transport: any HTTPTransport
    private let apiBase: URL
    private let expiration = Mutex<Date?>(nil)

    public static let apiVersion = "2026-03-10"
    static let blobBatchSize = 100

    public init(
        owner: String, repository: String, branch: String = "main", token: String,
        transport: any HTTPTransport = URLSessionTransport(),
        apiBase: URL = URL(string: "https://api.github.com")!
    ) {
        self.owner = owner
        self.repository = repository
        self.branch = branch
        self.token = token
        self.transport = transport
        self.apiBase = apiBase
    }

    /// When the token expires, from the `GitHub-Authentication-Token-Expiration`
    /// header of the latest reply that had one.
    public var tokenExpiration: Date? {
        expiration.withLock { $0 }
    }

    // MARK: - GitHubRemote

    public func head(ifNoneMatch etag: String?) async throws -> HeadResponse {
        let headers = etag.map { ["If-None-Match": $0] } ?? [:]
        let (data, response) = try await send(restRequest("git/ref/heads/\(branch)", headers: headers))
        if response.statusCode == 304 {
            return .notModified
        }
        let ref = try Self.decode(RefReply.self, from: data)
        return .head(commit: ref.object.sha, etag: response.value(forHTTPHeaderField: "ETag"))
    }

    public func files(commit: String) async throws -> [TreeEntry] {
        let (commitData, _) = try await send(restRequest("git/commits/\(commit)"))
        let tree = try Self.decode(CommitReply.self, from: commitData).tree.sha
        let (treeData, _) = try await send(
            restRequest("git/trees/\(tree)", query: [URLQueryItem(name: "recursive", value: "1")])
        )
        let listing = try Self.decode(TreeReply.self, from: treeData)
        guard !listing.truncated else {
            throw GitHubError.truncatedTree
        }
        return listing.tree.filter { $0.type == "blob" }.map { TreeEntry(path: $0.path, sha: $0.sha) }
    }

    public func blobs(_ shas: [String]) async throws -> [String: [UInt8]] {
        let unique = Set(shas).sorted()
        guard unique.allSatisfy(Self.isObjectID) else {
            throw GitHubError.unexpectedResponse("not a git object id")
        }
        var contents: [String: [UInt8]] = [:]
        for start in stride(from: 0, to: unique.count, by: Self.blobBatchSize) {
            let batch = Array(unique[start ..< min(start + Self.blobBatchSize, unique.count)])
            let fields = batch.enumerated().map { index, sha in
                "b\(index): object(oid: \"\(sha)\") { ... on Blob { text isBinary isTruncated } }"
            }.joined(separator: " ")
            let query = "query($owner: String!, $name: String!) { repository(owner: $owner, name: $name) { \(fields) } }"
            let reply: BlobsReply = try await graphQL(query, variables: RepositoryVariables(owner: owner, name: repository))
            for (index, sha) in batch.enumerated() {
                if let blob = reply.repository?.objects["b\(index)"] ?? nil, let text = blob.text,
                   blob.isBinary != true, blob.isTruncated != true {
                    contents[sha] = Array(text.utf8)
                } else {
                    // Binary or large files come whole from REST instead.
                    let (data, _) = try await send(restRequest("git/blobs/\(sha)", accept: "application/vnd.github.raw+json"))
                    contents[sha] = Array(data)
                }
            }
        }
        return contents
    }

    public func commit(_ changes: [String: FileChange], message: CommitMessage, expectedHead: String) async throws -> String {
        var additions: [CommitInput.Addition] = []
        var deletions: [CommitInput.Deletion] = []
        for (path, change) in changes.sorted(by: { $0.key < $1.key }) {
            switch change {
            case .write(let bytes):
                additions.append(.init(path: path, contents: Data(bytes).base64EncodedString()))
            case .delete:
                deletions.append(.init(path: path))
            }
        }
        let input = CommitInput(
            branch: .init(repositoryNameWithOwner: "\(owner)/\(repository)", branchName: branch),
            message: .init(headline: message.headline, body: message.body),
            expectedHeadOid: expectedHead,
            fileChanges: .init(additions: additions, deletions: deletions)
        )
        let mutation = """
            mutation($input: CreateCommitOnBranchInput!) { createCommitOnBranch(input: $input) { commit { oid } } }
            """
        let reply: CreateCommitReply = try await graphQL(mutation, variables: ["input": input])
        guard let oid = reply.createCommitOnBranch?.commit?.oid else {
            throw GitHubError.unexpectedResponse("createCommitOnBranch returned no commit")
        }
        return oid
    }

    public func recentCommits(limit: Int) async throws -> [CommitSummary] {
        let query = """
            query($owner: String!, $name: String!, $ref: String!, $limit: Int!) {
              repository(owner: $owner, name: $name) {
                ref(qualifiedName: $ref) { target { ... on Commit { history(first: $limit) { nodes { oid message } } } } }
              }
            }
            """
        let variables = HistoryVariables(owner: owner, name: repository, ref: "refs/heads/\(branch)", limit: limit)
        let reply: HistoryReply = try await graphQL(query, variables: variables)
        let nodes = reply.repository?.ref?.target?.history?.nodes ?? []
        return nodes.map { CommitSummary(oid: $0.oid, message: $0.message) }
    }

    // MARK: - Requests

    private func restRequest(
        _ path: String, query: [URLQueryItem] = [], accept: String = "application/vnd.github+json",
        headers: [String: String] = [:]
    ) -> URLRequest {
        var components = URLComponents(
            url: apiBase.appending(path: "repos/\(owner)/\(repository)/\(path)"), resolvingAgainstBaseURL: false
        )!
        if !query.isEmpty {
            components.queryItems = query
        }
        var request = URLRequest(url: components.url!)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue(accept, forHTTPHeaderField: "Accept")
        request.setValue(Self.apiVersion, forHTTPHeaderField: "X-GitHub-Api-Version")
        for (name, value) in headers {
            request.setValue(value, forHTTPHeaderField: name)
        }
        return request
    }

    private func graphQL<Variables: Encodable, Reply: Decodable>(
        _ query: String, variables: Variables
    ) async throws -> Reply {
        var request = URLRequest(url: apiBase.appending(path: "graphql"))
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(GraphQLRequest(query: query, variables: variables))
        let (data, _) = try await send(request)
        let reply = try Self.decode(GraphQLReply<Reply>.self, from: data)
        if let errors = reply.errors, !errors.isEmpty {
            throw Self.error(from: errors)
        }
        guard let result = reply.data else {
            throw GitHubError.unexpectedResponse("GraphQL reply without data")
        }
        return result
    }

    private func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await transport.send(request)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw GitHubError.network(String(describing: error))
        }
        noteTokenExpiration(response)
        switch response.statusCode {
        case 200 ..< 300, 304:
            return (data, response)
        case 401:
            throw GitHubError.unauthorized
        case 403, 429:
            if response.statusCode == 429 || response.value(forHTTPHeaderField: "x-ratelimit-remaining") == "0"
                || response.value(forHTTPHeaderField: "retry-after") != nil {
                throw GitHubError.rateLimited(until: Self.retryDate(response))
            }
            throw GitHubError.forbidden(Self.message(in: data))
        case 404:
            throw GitHubError.notFound
        case 409:
            throw GitHubError.emptyRepository
        case 500...:
            throw GitHubError.server(status: response.statusCode)
        default:
            throw GitHubError.unexpectedResponse("HTTP \(response.statusCode): \(Self.message(in: data))")
        }
    }

    private func noteTokenExpiration(_ response: HTTPURLResponse) {
        guard let value = response.value(forHTTPHeaderField: "GitHub-Authentication-Token-Expiration"),
              let date = TokenExpiration.parse(value),
              // GitHub once sent the time of the request instead for a while;
              // a token that works now does not expire within minutes.
              date > Date().addingTimeInterval(600)
        else { return }
        expiration.withLock { $0 = date }
    }

    // MARK: - Replies

    static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw GitHubError.unexpectedResponse("could not read the reply: \(error)")
        }
    }

    static func error(from errors: [GraphQLError]) -> GitHubError {
        if errors.contains(where: { $0.type == "STALE_DATA" || $0.message.contains("Expected branch to point to") }) {
            return .staleHead
        }
        if errors.contains(where: { $0.type == "NOT_FOUND" }) {
            return .notFound
        }
        if errors.contains(where: { $0.type == "RATE_LIMITED" }) {
            return .rateLimited(until: nil)
        }
        if let forbidden = errors.first(where: { $0.type == "FORBIDDEN" }) {
            return .forbidden(forbidden.message)
        }
        return .graphQL(errors.map(\.message))
    }

    private static func retryDate(_ response: HTTPURLResponse) -> Date? {
        if let seconds = response.value(forHTTPHeaderField: "retry-after").flatMap(Double.init) {
            return Date().addingTimeInterval(seconds)
        }
        if let reset = response.value(forHTTPHeaderField: "x-ratelimit-reset").flatMap(Double.init) {
            return Date(timeIntervalSince1970: reset)
        }
        return nil
    }

    private static func message(in data: Data) -> String {
        struct Message: Decodable { let message: String }
        if let message = try? JSONDecoder().decode(Message.self, from: data) {
            return message.message
        }
        return String(decoding: data.prefix(200), as: UTF8.self)
    }

    static func isObjectID(_ text: String) -> Bool {
        text.utf8.count == 40 && text.utf8.allSatisfy { (48 ... 57).contains($0) || (97 ... 102).contains($0) }
    }
}

// MARK: - Wire formats

struct RefReply: Decodable {
    struct Object: Decodable {
        let sha: String
    }

    let object: Object
}

struct CommitReply: Decodable {
    struct Tree: Decodable {
        let sha: String
    }

    let tree: Tree
}

struct TreeReply: Decodable {
    struct Entry: Decodable {
        let path: String
        let type: String
        let sha: String
    }

    let tree: [Entry]
    let truncated: Bool
}

struct GraphQLRequest<Variables: Encodable>: Encodable {
    let query: String
    let variables: Variables
}

struct GraphQLReply<Result: Decodable>: Decodable {
    let data: Result?
    let errors: [GraphQLError]?
}

struct GraphQLError: Decodable {
    let type: String?
    let message: String
}

struct RepositoryVariables: Encodable {
    let owner: String
    let name: String
}

struct HistoryVariables: Encodable {
    let owner: String
    let name: String
    let ref: String
    let limit: Int
}

struct BlobsReply: Decodable {
    struct Objects: Decodable {
        let objects: [String: Blob?]

        init(from decoder: any Decoder) throws {
            objects = try decoder.singleValueContainer().decode([String: Blob?].self)
        }
    }

    struct Blob: Decodable {
        let text: String?
        let isBinary: Bool?
        let isTruncated: Bool?
    }

    let repository: Objects?
}

struct CommitInput: Encodable {
    struct Branch: Encodable {
        let repositoryNameWithOwner: String
        let branchName: String
    }

    struct Message: Encodable {
        let headline: String
        let body: String
    }

    struct Addition: Encodable {
        let path: String
        let contents: String
    }

    struct Deletion: Encodable {
        let path: String
    }

    struct FileChanges: Encodable {
        let additions: [Addition]
        let deletions: [Deletion]
    }

    let branch: Branch
    let message: Message
    let expectedHeadOid: String
    let fileChanges: FileChanges
}

struct CreateCommitReply: Decodable {
    struct Payload: Decodable {
        struct Commit: Decodable {
            let oid: String
        }

        let commit: Commit?
    }

    let createCommitOnBranch: Payload?
}

struct HistoryReply: Decodable {
    struct Repository: Decodable {
        struct Ref: Decodable {
            struct Target: Decodable {
                struct History: Decodable {
                    struct Node: Decodable {
                        let oid: String
                        let message: String
                    }

                    let nodes: [Node]
                }

                let history: History?
            }

            let target: Target?
        }

        let ref: Ref?
    }

    let repository: Repository?
}

/// Reads the `GitHub-Authentication-Token-Expiration` header, which comes as
/// `2027-09-25 12:00:00 +0900` or `2027-09-25 03:00:00 UTC`.
enum TokenExpiration {
    static func parse(_ value: String) -> Date? {
        let parts = value.split(separator: " ")
        guard parts.count == 3 else { return nil }
        let date = parts[0].split(separator: "-").compactMap { Int($0) }
        let time = parts[1].split(separator: ":").compactMap { Int($0) }
        guard date.count == 3, time.count == 3 else { return nil }
        let zone = parts[2]
        let offset: Int
        if zone == "UTC" || zone == "GMT" {
            offset = 0
        } else if zone.count == 5, let sign = zone.first, sign == "+" || sign == "-",
                  let hours = Int(zone.dropFirst().prefix(2)), let minutes = Int(zone.suffix(2)) {
            offset = (hours * 3600 + minutes * 60) * (sign == "-" ? -1 : 1)
        } else {
            return nil
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let components = DateComponents(
            year: date[0], month: date[1], day: date[2], hour: time[0], minute: time[1], second: time[2]
        )
        return calendar.date(from: components).map { $0.addingTimeInterval(TimeInterval(-offset)) }
    }
}
