import Domain
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import GitHubSync
import Testing

@Suite struct GitHubClientTests {
    let headSHA = String(repeating: "c", count: 40)

    func client(_ transport: ScriptedTransport) -> GitHubClient {
        GitHubClient(owner: "nasa9084", repository: "plants-data", token: "TOKEN", transport: transport)
    }

    @Test func readsTheHeadWithAnETag() async throws {
        let sha = headSHA
        let transport = ScriptedTransport { request in
            if request.value(forHTTPHeaderField: "If-None-Match") == #""etag-1""# {
                return (304, [:], Data())
            }
            return (200, ["ETag": #""etag-1""#], json(#"{"ref":"refs/heads/main","object":{"sha":"\#(sha)","type":"commit"}}"#))
        }
        let github = client(transport)
        #expect(try await github.head(ifNoneMatch: nil) == .head(commit: sha, etag: #""etag-1""#))
        #expect(try await github.head(ifNoneMatch: #""etag-1""#) == .notModified)

        let request = try #require(transport.requests.first)
        #expect(request.url?.absoluteString == "https://api.github.com/repos/nasa9084/plants-data/git/ref/heads/main")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer TOKEN")
        #expect(request.value(forHTTPHeaderField: "Accept") == "application/vnd.github+json")
        #expect(request.value(forHTTPHeaderField: "X-GitHub-Api-Version") == "2026-03-10")
    }

    @Test func listsTheFilesOfACommit() async throws {
        let transport = ScriptedTransport { request in
            let url = try #require(request.url)
            if url.path.hasSuffix("/git/commits/abc") {
                return (200, [:], json(#"{"sha":"abc","tree":{"sha":"tree1"}}"#))
            }
            #expect(url.path.hasSuffix("/git/trees/tree1"))
            #expect(url.query == "recursive=1")
            return (200, [:], json("""
                {"sha":"tree1","truncated":false,"tree":[
                  {"path":"plants","mode":"040000","type":"tree","sha":"t2"},
                  {"path":"plants/01JT0PP4G05MPBXCF2XB0M392T.json","mode":"100644","type":"blob","sha":"b1","size":10},
                  {"path":"README.md","mode":"100644","type":"blob","sha":"b2","size":5}
                ]}
                """))
        }
        let files = try await client(transport).files(commit: "abc")
        #expect(files == [
            TreeEntry(path: "plants/01JT0PP4G05MPBXCF2XB0M392T.json", sha: "b1"),
            TreeEntry(path: "README.md", sha: "b2"),
        ])
    }

    @Test func refusesATruncatedTree() async {
        let transport = ScriptedTransport { request in
            if request.url!.path.contains("/git/commits/") {
                return (200, [:], json(#"{"tree":{"sha":"tree1"}}"#))
            }
            return (200, [:], json(#"{"tree":[],"truncated":true}"#))
        }
        await #expect(throws: GitHubError.truncatedTree) { try await client(transport).files(commit: "abc") }
    }

    @Test func fetchesBlobsHundredAtATime() async throws {
        let shas = (0 ..< 150).map { GitBlob.id(of: Array("file \($0)".utf8)) }
        let binary = shas[7]
        let transport = ScriptedTransport { request in
            let url = try #require(request.url)
            if url.path.hasSuffix("/git/blobs/\(binary)") {
                #expect(request.value(forHTTPHeaderField: "Accept") == "application/vnd.github.raw+json")
                return (200, [:], Data([0xFF, 0x00]))
            }
            #expect(url.path == "/graphql")
            let body = try graphQLBody(request)
            let query = try #require(body["query"] as? String)
            let variables = try #require(body["variables"] as? [String: Any])
            #expect(variables["owner"] as? String == "nasa9084")
            #expect(variables["name"] as? String == "plants-data")
            // Answer each alias: bN: object(oid: "...")
            var fields: [String] = []
            for match in query.matches(of: /(b\d+): object\(oid: "([0-9a-f]{40})"\)/) {
                let alias = String(match.1)
                let sha = String(match.2)
                let index = try #require(shas.firstIndex(of: sha))
                if sha == binary {
                    fields.append(#""\#(alias)":{"text":null,"isBinary":true,"isTruncated":false}"#)
                } else {
                    fields.append(#""\#(alias)":{"text":"file \#(index)","isBinary":false,"isTruncated":false}"#)
                }
            }
            #expect(fields.count <= 100)
            return (200, [:], json(#"{"data":{"repository":{\#(fields.joined(separator: ","))}}}"#))
        }
        let contents = try await client(transport).blobs(shas + [shas[0]])
        #expect(contents.count == 150)
        #expect(contents[shas[3]] == Array("file 3".utf8))
        #expect(contents[binary] == [0xFF, 0x00])
        let graphQLCalls = transport.requests.filter { $0.url?.path == "/graphql" }
        #expect(graphQLCalls.count == 2)
    }

    @Test func commitsThroughCreateCommitOnBranch() async throws {
        let transport = ScriptedTransport { request in
            #expect(request.httpMethod == "POST")
            let body = try graphQLBody(request)
            let query = try #require(body["query"] as? String)
            #expect(query.contains("createCommitOnBranch(input: $input)"))
            let variables = try #require(body["variables"] as? [String: Any])
            let input = try #require(variables["input"] as? [String: Any])
            let branch = try #require(input["branch"] as? [String: String])
            #expect(branch == ["repositoryNameWithOwner": "nasa9084/plants-data", "branchName": "main"])
            #expect(input["expectedHeadOid"] as? String == "c1")
            let message = try #require(input["message"] as? [String: String])
            #expect(message["headline"] == "施肥 1件")
            let changes = try #require(input["fileChanges"] as? [String: Any])
            let additions = try #require(changes["additions"] as? [[String: String]])
            #expect(additions.map { $0["path"] } == ["events/2026/09/a.json", "plants/b.json"])
            #expect(additions[0]["contents"].flatMap { Data(base64Encoded: $0) } == Data("{}\n".utf8))
            let deletions = try #require(changes["deletions"] as? [[String: String]])
            #expect(deletions == [["path": "events/2026/08/a.json"]])
            return (200, [:], json(#"{"data":{"createCommitOnBranch":{"commit":{"oid":"c2"}}}}"#))
        }
        let oid = try await client(transport).commit(
            [
                "plants/b.json": .write(Array("{\"n\":1}\n".utf8)),
                "events/2026/09/a.json": .write(Array("{}\n".utf8)),
                "events/2026/08/a.json": .delete,
            ],
            message: CommitMessage(headline: "施肥 1件", body: "Plantlog-Push: X"),
            expectedHead: "c1"
        )
        #expect(oid == "c2")
    }

    @Test func movedBranchIsAStaleHead() async {
        let transport = ScriptedTransport { _ in
            (200, [:], json(#"""
                {"data":{"createCommitOnBranch":null},"errors":[{"type":"STALE_DATA","path":["createCommitOnBranch"],
                "message":"Expected branch to point to \"c1\" but it did not. Pull and try again."}]}
                """#))
        }
        await #expect(throws: GitHubError.staleHead) {
            try await client(transport).commit([:], message: CommitMessage(headline: "x", body: ""), expectedHead: "c1")
        }
    }

    @Test func otherGraphQLErrorsKeepTheirMessages() async {
        let transport = ScriptedTransport { _ in
            (200, [:], json(#"{"data":null,"errors":[{"message":"Something went wrong"}]}"#))
        }
        await #expect(throws: GitHubError.graphQL(["Something went wrong"])) {
            try await client(transport).recentCommits(limit: 5)
        }
    }

    @Test func readsRecentCommits() async throws {
        let transport = ScriptedTransport { request in
            let variables = try #require(try graphQLBody(request)["variables"] as? [String: Any])
            #expect(variables["ref"] as? String == "refs/heads/main")
            #expect(variables["limit"] as? Int == 30)
            return (200, [:], json(#"""
                {"data":{"repository":{"ref":{"target":{"history":{"nodes":[
                  {"oid":"c2","message":"施肥 1件\n\nPlantlog-Push: P1"},{"oid":"c1","message":"Initial scaffold"}]}}}}}}
                """#))
        }
        let commits = try await client(transport).recentCommits(limit: 30)
        #expect(commits.map(\.oid) == ["c2", "c1"])
        #expect(CommitMessage.pushID(in: commits[0].message) == "P1")
    }

    @Test(arguments: [
        (401, [String: String](), GitHubError.unauthorized),
        (403, ["x-ratelimit-remaining": "0", "x-ratelimit-reset": "1790000000"],
         GitHubError.rateLimited(until: Date(timeIntervalSince1970: 1_790_000_000))),
        (403, [:], GitHubError.forbidden("Resource not accessible by personal access token")),
        (404, [:], GitHubError.notFound),
        (409, [:], GitHubError.emptyRepository),
        (502, [:], GitHubError.server(status: 502)),
    ])
    func mapsHTTPErrors(_ status: Int, _ headers: [String: String], _ expected: GitHubError) async {
        let transport = ScriptedTransport { _ in
            (status, headers, json(#"{"message":"Resource not accessible by personal access token"}"#))
        }
        await #expect(throws: expected) { try await client(transport).head(ifNoneMatch: nil) }
    }

    @Test func transportFailuresAreNetworkErrors() async {
        let transport = ScriptedTransport { _ in throw URLError(.notConnectedToInternet) }
        let error = await #expect(throws: GitHubError.self) { try await client(transport).head(ifNoneMatch: nil) }
        guard case .network? = error else {
            Issue.record("expected a network error, got \(String(describing: error))")
            return
        }
        #expect(error?.mayHaveLanded == true)
    }

    @Test func remembersWhenTheTokenExpires() async throws {
        let sha = headSHA
        let transport = ScriptedTransport { _ in
            (200, ["GitHub-Authentication-Token-Expiration": "2027-09-25 12:00:00 +0900"],
             json(#"{"object":{"sha":"\#(sha)"}}"#))
        }
        let github = client(transport)
        #expect(github.tokenExpiration == nil)
        _ = try await github.head(ifNoneMatch: nil)
        #expect(github.tokenExpiration == Date(timeIntervalSince1970: 1_821_841_200)) // 2027-09-25T03:00:00Z
    }

    @Test func ignoresAnExpirationThatIsReallyTheRequestTime() async throws {
        let sha = headSHA
        let now = TokenExpirationTests.format(Date())
        let transport = ScriptedTransport { _ in
            (200, ["GitHub-Authentication-Token-Expiration": now], json(#"{"object":{"sha":"\#(sha)"}}"#))
        }
        let github = client(transport)
        _ = try await github.head(ifNoneMatch: nil)
        #expect(github.tokenExpiration == nil)
    }
}

@Suite struct TokenExpirationTests {
    static func format(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        func pad(_ n: Int?) -> String { n.map { $0 < 10 ? "0\($0)" : "\($0)" } ?? "00" }
        return "\(c.year!)-\(pad(c.month))-\(pad(c.day)) \(pad(c.hour)):\(pad(c.minute)):\(pad(c.second)) UTC"
    }

    @Test(arguments: [
        ("2027-09-25 12:00:00 +0900", 1_821_841_200.0),
        ("2027-09-25 03:00:00 UTC", 1_821_841_200.0),
        ("2023-04-26 23:23:18 +0200", 1_682_544_198.0),
        ("2023-01-31 23:00:00 -0130", 1_675_211_400.0),
    ])
    func parses(_ text: String, _ seconds: Double) {
        #expect(TokenExpiration.parse(text) == Date(timeIntervalSince1970: seconds))
    }

    @Test(arguments: ["", "2027-09-25", "2027-09-25T03:00:00Z", "2027-09-25 03:00:00 JST", "soon"])
    func rejects(_ text: String) {
        #expect(TokenExpiration.parse(text) == nil)
    }
}

@Suite struct GitBlobTests {
    @Test func sha1MatchesKnownVectors() {
        func hex(_ bytes: [UInt8]) -> String { bytes.map { String($0, radix: 16).count == 1 ? "0" + String($0, radix: 16) : String($0, radix: 16) }.joined() }
        #expect(hex(SHA1.hash(Array("abc".utf8))) == "a9993e364706816aba3e25717850c26c9cd0d89d")
        #expect(hex(SHA1.hash([])) == "da39a3ee5e6b4b0d3255bfef95601890afd80709")
        #expect(hex(SHA1.hash(Array(repeating: UInt8(ascii: "a"), count: 1_000_000))) == "34aa973cd4c4daa4f61eeb2bdbad27316534016f")
    }

    @Test func blobIDsMatchGit() {
        // Values from `git hash-object`.
        #expect(GitBlob.id(of: Array("hello\n".utf8)) == "ce013625030ba8dba906f756967f9e9ca394464a")
        #expect(GitBlob.id(of: []) == "e69de29bb2d1d6434b8b29ae775ad8c2e48c5391")
        let text = String(repeating: "日本語 🌱\n", count: 1000)
        #expect(GitBlob.id(of: Array(text.utf8)) == "cc1aa53256a4759bb1962847177eef56a68f6c31")
    }
}

@Suite struct CommitMessageTests {
    @Test func summarizesChangesInJapanese() {
        let plant = Sample.plantA
        var renamed = plant
        renamed.name = "別名"
        let changes: [Change] = [
            .create(.event(Event(type: .fertilize, date: day("2026-09-25"), plantIds: [plant.id]))),
            .create(.event(Event(type: .fertilize, date: day("2026-09-25"), plantIds: [plant.id]))),
            Change.edit(from: .plant(plant), to: .plant(renamed))!,
        ]
        let message = CommitMessage.summarizing(changes, device: "iPhone", pushID: "01M3X")
        #expect(message.headline == "施肥 2件、植物の編集 1件")
        #expect(message.body == "Plantlog-Device: iPhone\nPlantlog-Push: 01M3X")
        #expect(CommitMessage.pushID(in: message.headline + "\n\n" + message.body) == "01M3X")
    }

    @Test func longSummariesAreCut() {
        let changes: [Change] = [
            .create(.vendor(Vendor(name: "a"))), .create(.fair(Fair(name: "b"))),
            .create(.material(Material(kind: .fertilizer, name: "c"))), .attachPhotos(event: Sample.fertilize.id, []),
        ]
        let message = CommitMessage.summarizing(changes, device: "iPhone", pushID: "P")
        #expect(message.headline == "購入場所の追加 1件、即売会の追加 1件、資材の追加 1件ほか")
    }

    @Test func messagesWithoutAPushID() {
        #expect(CommitMessage.pushID(in: "Initial scaffold") == nil)
    }
}
