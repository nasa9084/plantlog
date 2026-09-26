import Domain
import Foundation

/// The branch of the data repository on GitHub, as the sync engine needs it.
/// ``GitHubClient`` implements it over the network; tests use a fake.
public protocol GitHubRemote: Sendable {
    /// The commit the branch points to, or `.notModified` when the ref still
    /// has the ETag `etag`. A 304 reply does not count against the rate limit.
    func head(ifNoneMatch etag: String?) async throws -> HeadResponse

    /// Every file of the commit, with its blob SHA.
    func files(commit: String) async throws -> [TreeEntry]

    /// File contents by blob SHA.
    func blobs(_ shas: [String]) async throws -> [String: [UInt8]]

    /// Commits `changes` on top of `expectedHead` and returns the new commit.
    /// Throws ``GitHubError/staleHead`` when the branch has moved on.
    func commit(_ changes: [String: FileChange], message: CommitMessage, expectedHead: String) async throws -> String

    /// The latest commits on the branch, newest first.
    func recentCommits(limit: Int) async throws -> [CommitSummary]
}

public enum HeadResponse: Sendable, Equatable {
    case notModified
    case head(commit: String, etag: String?)
}

public struct TreeEntry: Sendable, Equatable {
    public let path: String
    public let sha: String

    public init(path: String, sha: String) {
        self.path = path
        self.sha = sha
    }
}

public struct CommitSummary: Sendable, Equatable {
    public let oid: String
    public let message: String

    public init(oid: String, message: String) {
        self.oid = oid
        self.message = message
    }
}

public enum GitHubError: Error, Equatable, Sendable {
    /// The token is wrong, revoked or expired (401).
    case unauthorized
    /// The token lacks a permission (403), with GitHub's message.
    case forbidden(String)
    /// The repository or branch does not exist, or the token cannot see it.
    case notFound
    /// The branch has no commit yet.
    case emptyRepository
    case rateLimited(until: Date?)
    /// The branch moved after the commit was prepared.
    case staleHead
    /// The tree has more files than one listing returns.
    case truncatedTree
    case server(status: Int)
    /// The request did not complete; a commit may or may not have been made.
    case network(String)
    case unexpectedResponse(String)
    case graphQL([String])

    /// Whether a commit request that failed this way may have created the
    /// commit anyway (the reply was lost, or the server failed after writing).
    public var mayHaveLanded: Bool {
        switch self {
        case .network, .server: true
        default: false
        }
    }
}
