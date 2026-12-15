import Foundation
@testable import HealthCore

final class FakeGitHubRepository: @unchecked Sendable {
    enum Node: Equatable {
        case blob(String)
        case tree(String)
    }

    private let lock = NSLock()
    private var blobs: [String: Data] = [:]
    private var trees: [String: [String: Node]] = [:]
    private var commits: [String: (tree: String, parents: [String])] = [:]
    private var head: String
    private var counter = 0
    private var patchHooks: [() -> GitHubMockTransport.Response?] = []
    var blobReadStatus: Int?
    var blobReadFailures = 0
    var truncatedTrees = false
    var sizeOverrides: [String: Int] = [:]
    var staleRefOnce: String?
    private var isEmpty: Bool

    init(empty: Bool) {
        isEmpty = empty
        head = ""
        let tree = storeTree([:])
        head = storeCommit(tree: tree, parents: [])
    }

    init() {
        isEmpty = false
        head = ""
        let tree = storeTree([:])
        head = storeCommit(tree: tree, parents: [])
    }

    var headSha: String { locked { head } }

    func onNextPatch(_ hook: @escaping () -> GitHubMockTransport.Response?) {
        locked { patchHooks.append(hook) }
    }

    func commitDirectly(files: [String: Data]) {
        locked {
            var tree = commits[head]?.tree ?? ""
            for (path, data) in files {
                let sha = storeBlob(data)
                tree = insert(.blob(sha), at: path.split(separator: "/").map(String.init), into: tree)
            }
            head = storeCommit(tree: tree, parents: [head])
        }
    }

    func removeDirectly(paths: [String]) {
        locked {
            var tree = commits[head]?.tree ?? ""
            for path in paths {
                tree = insert(nil, at: path.split(separator: "/").map(String.init), into: tree)
            }
            head = storeCommit(tree: tree, parents: [head])
        }
    }

    func file(_ path: String) -> Data? {
        locked {
            guard let tree = commits[head]?.tree,
                  case .blob(let sha)? = lookup(path.split(separator: "/").map(String.init), in: tree) else { return nil }
            return blobs[sha]
        }
    }

    func text(_ path: String) -> String? {
        file(path).map { String(decoding: $0, as: UTF8.self) }
    }

    func install(branch: String = "main") {
        GitHubMockTransport.addRoute(matcher: { _ in true }, responder: { [self] request in
            respond(to: request, branch: branch)
        })
    }

    private func respond(to request: URLRequest, branch: String) -> GitHubMockTransport.Response {
        let method = (request.httpMethod ?? "GET").uppercased()
        let path = request.url?.path ?? ""
        let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        return locked {
            if isEmpty {
                if method == "PUT", let filePath = suffix(path, after: "/contents/") {
                    let data = Data(base64Encoded: body["content"] as? String ?? "") ?? Data()
                    let tree = insert(.blob(storeBlob(data)), at: filePath.split(separator: "/").map(String.init), into: storeTree([:]))
                    head = storeCommit(tree: tree, parents: [])
                    isEmpty = false
                    return .json(["commit": ["sha": head]], statusCode: 201)
                }
                return .json(["message": "Git Repository is empty."], statusCode: 409)
            }
            if method == "GET", path.hasSuffix("/git/ref/heads/\(branch)") {
                if let stale = staleRefOnce {
                    staleRefOnce = nil
                    return .json(["ref": "refs/heads/\(branch)", "object": ["sha": stale, "type": "commit", "url": "u"]])
                }
                return .json(["ref": "refs/heads/\(branch)", "object": ["sha": head, "type": "commit", "url": "u"]])
            }
            if method == "GET", let sha = suffix(path, after: "/git/commits/"), let commit = commits[sha] {
                return .json(["sha": sha, "tree": ["sha": commit.tree, "url": "u"]])
            }
            if method == "GET", let sha = suffix(path, after: "/git/trees/"), let tree = trees[sha] {
                let items: [[String: Any]] = tree.keys.sorted().map { name in
                    switch tree[name]! {
                    case .blob(let blobSha):
                        return ["path": name, "mode": "100644", "type": "blob", "sha": blobSha, "size": sizeOverrides[name] ?? blobs[blobSha]?.count ?? 0]
                    case .tree(let treeSha):
                        return ["path": name, "mode": "040000", "type": "tree", "sha": treeSha]
                    }
                }
                return .json(["sha": sha, "tree": items, "truncated": truncatedTrees])
            }
            if method == "GET", let sha = suffix(path, after: "/git/blobs/"), let data = blobs[sha] {
                if let blobReadStatus { return .json(["message": "boom"], statusCode: blobReadStatus) }
                if blobReadFailures > 0 {
                    blobReadFailures -= 1
                    return .json(["message": "bad gateway"], statusCode: 502)
                }
                let wrapped = data.base64EncodedString(options: [.lineLength64Characters, .endLineWithLineFeed])
                return .json(["sha": sha, "content": wrapped, "encoding": "base64"])
            }
            if method == "POST", path.hasSuffix("/git/blobs") {
                let data = Data(base64Encoded: body["content"] as? String ?? "") ?? Data()
                let sha = storeBlob(data)
                return .json(["sha": sha, "url": "u"], statusCode: 201)
            }
            if method == "POST", path.hasSuffix("/git/trees") {
                var tree = body["base_tree"] as? String ?? storeTree([:])
                for entry in body["tree"] as? [[String: Any]] ?? [] {
                    guard let entryPath = entry["path"] as? String else { continue }
                    let parts = entryPath.split(separator: "/").map(String.init)
                    if let sha = entry["sha"] as? String {
                        tree = insert(.blob(sha), at: parts, into: tree)
                    } else if entry["sha"] is NSNull {
                        tree = insert(nil, at: parts, into: tree)
                    }
                }
                return .json(["sha": tree, "url": "u"], statusCode: 201)
            }
            if method == "POST", path.hasSuffix("/git/commits") {
                let sha = storeCommit(tree: body["tree"] as? String ?? "", parents: body["parents"] as? [String] ?? [])
                return .json(["sha": sha, "url": "u", "html_url": "https://github.com/alice/health/commit/\(sha)"], statusCode: 201)
            }
            if method == "PATCH", path.hasSuffix("/git/refs/heads/\(branch)") {
                if !patchHooks.isEmpty {
                    let hook = patchHooks.removeFirst()
                    lock.unlock()
                    let override = hook()
                    lock.lock()
                    if let override { return override }
                }
                let sha = body["sha"] as? String ?? ""
                guard commits[sha]?.parents.first == head else {
                    return .json(["message": "Update is not a fast forward"], statusCode: 422)
                }
                head = sha
                return .json(["ref": "refs/heads/\(branch)", "object": ["sha": sha, "type": "commit", "url": "u"]])
            }
            return GitHubMockTransport.Response(statusCode: 404, body: Data("{}".utf8))
        }
    }

    private func suffix(_ path: String, after marker: String) -> String? {
        guard let range = path.range(of: marker) else { return nil }
        return String(path[range.upperBound...])
    }

    private func nextSha(_ prefix: String) -> String {
        counter += 1
        return "\(prefix)\(counter)"
    }

    private func storeBlob(_ data: Data) -> String {
        if let existing = blobs.first(where: { $0.value == data })?.key { return existing }
        let sha = nextSha("blob")
        blobs[sha] = data
        return sha
    }

    private func storeTree(_ entries: [String: Node]) -> String {
        if let existing = trees.first(where: { $0.value == entries })?.key { return existing }
        let sha = nextSha("tree")
        trees[sha] = entries
        return sha
    }

    private func storeCommit(tree: String, parents: [String]) -> String {
        let sha = nextSha("commit")
        commits[sha] = (tree, parents)
        return sha
    }

    private func insert(_ node: Node?, at parts: [String], into treeSha: String) -> String {
        var entries = trees[treeSha] ?? [:]
        guard let name = parts.first else { return treeSha }
        if parts.count == 1 {
            entries[name] = node
        } else {
            var child = storeTree([:])
            if case .tree(let existing)? = entries[name] { child = existing }
            entries[name] = .tree(insert(node, at: Array(parts.dropFirst()), into: child))
        }
        return storeTree(entries)
    }

    private func lookup(_ parts: [String], in treeSha: String) -> Node? {
        guard let name = parts.first, let node = trees[treeSha]?[name] else { return nil }
        if parts.count == 1 { return node }
        guard case .tree(let child) = node else { return nil }
        return lookup(Array(parts.dropFirst()), in: child)
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}
