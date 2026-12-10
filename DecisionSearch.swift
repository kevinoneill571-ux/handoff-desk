import Foundation

struct DecisionEvidence: Codable, Identifiable, Sendable {
    let id: String
    let title: String
    let body: String
    let date: String
    let kind: String
    let url: URL?
    let pullRequest: Int?

    var rationale: [String] { DecisionSearch.rationale(in: body) }
}

struct DecisionResults: Codable, Sendable {
    var evidence: [DecisionEvidence]
    var repository: String?
    var notice: String?
    var githubSearchURL: URL?
}

enum DecisionSearch {
    static func terms(in query: String) -> [String] {
        let connectingWords: Set<String> = [
            "a", "an", "are", "choose", "chosen", "did", "do", "does", "for", "from", "how", "is", "of", "the", "to", "use", "was", "we", "were", "what", "why", "you"
        ]
        let words = query.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map { String($0.prefix(40)) }
        let significantWords = words.filter { !connectingWords.contains($0.lowercased()) }
        return Array((significantWords.isEmpty ? words : significantWords).prefix(5))
    }

    static func rationale(in body: String) -> [String] {
        let sectionTitles: Set<String> = ["why", "rationale", "reason", "motivation",
                                          "motivation and context", "why this change", "why this change is needed"]
        let indicators = ["because", "so that", "to avoid", "due to", "trade-off", "tradeoff", "rationale",
                          "reason for", "in order to", "this allows", "this prevents", "instead of", "otherwise"]
        var rationaleSection = false
        var inCodeBlock = false
        var excerpts: [String] = []
        var fallback: [String] = []
        for part in body.split(whereSeparator: \.isNewline) {
            let line = part.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            if line.hasPrefix("```") || line.hasPrefix("~~~") {
                inCodeBlock.toggle()
                continue
            }
            guard !inCodeBlock else { continue }
            let heading = line.trimmingCharacters(in: CharacterSet(charactersIn: "#*: ").union(.whitespaces))
                .lowercased()
            if line.hasPrefix("#") || sectionTitles.contains(heading) {
                rationaleSection = sectionTitles.contains(heading)
                continue
            }
            let excerpt = line.count <= 350 ? line : String(line.prefix(349)) + "…"
            if rationaleSection {
                excerpts.append(excerpt)
            } else if indicators.contains(where: line.lowercased().contains) {
                fallback.append(excerpt)
            }
        }
        return Array((excerpts.isEmpty ? fallback : excerpts).prefix(3))
    }

    static func githubRepository(from remote: String?) -> String? {
        guard let remote else { return nil }
        let path: String
        if remote.hasPrefix("git@github.com:") {
            path = String(remote.dropFirst("git@github.com:".count))
        } else {
            guard let url = URL(string: remote), url.host?.lowercased() == "github.com" else { return nil }
            path = url.path
        }
        let components = path.split(separator: "/").map(String.init)
        guard components.count == 2 else { return nil }
        let repository = components[1].hasSuffix(".git") ? String(components[1].dropLast(4)) : components[1]
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
        guard !repository.isEmpty, [components[0], repository].allSatisfy({
            $0 != "." && $0 != ".." && $0.unicodeScalars.allSatisfy(allowed.contains)
        }) else { return nil }
        return components[0] + "/" + repository
    }

    static func local(path: String, terms: [String], repository: String?) -> [DecisionEvidence] {
        let format = "--format=%H%x1f%as%x1f%s%x1f%b%x1e"
        let arguments = ["log", "--all", "-n", "20", "--fixed-strings", "--regexp-ignore-case", "--all-match", format]
            + terms.map { "--grep=" + $0 }
        guard let output = Monitor.git(path, arguments) else { return [] }
        return output.split(separator: "\u{1e}").compactMap { record in
            let values = record.trimmingCharacters(in: .newlines)
                .split(separator: "\u{1f}", maxSplits: 3, omittingEmptySubsequences: false).map(String.init)
            guard values.count >= 3, values[0].count >= 40 else { return nil }
            let hash = values[0]
            let url = repository.flatMap { URL(string: "https://github.com/\($0)/commit/\(hash)") }
            return DecisionEvidence(id: hash, title: values[2], body: values.count == 4 ? values[3] : "",
                                    date: values[1], kind: "Git commit · " + String(hash.prefix(8)), url: url, pullRequest: nil)
        }
    }

    static func search(path: String, query: String, includeGitHub: Bool) async -> DecisionResults {
        let terms = terms(in: query)
        guard !terms.isEmpty else {
            return DecisionResults(evidence: [], notice: "Enter a topic or pull request number.")
        }
        guard Monitor.git(path, ["rev-parse", "--show-toplevel"]) != nil else {
            return DecisionResults(evidence: [], notice: "The selected project’s Git checkout is unavailable.")
        }
        let repository = githubRepository(from: Monitor.git(path, ["config", "--local", "--get", "remote.origin.url"]))
        let cleaned = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let numberText = cleaned.hasPrefix("#") ? String(cleaned.dropFirst()) : ""
        let pullNumber = Int(numberText).flatMap { $0 > 0 ? $0 : nil }
        let local = local(path: path, terms: pullNumber.map { ["#\($0)"] } ?? terms, repository: repository)
        guard includeGitHub else { return DecisionResults(evidence: local, repository: repository) }
        guard let repository else {
            return DecisionResults(evidence: local, notice: "This checkout has no GitHub origin. Showing local Git results.")
        }
        let keywords = terms.map { "\"\($0)\"" }.joined(separator: " ")
        let githubQuery = "\(keywords) is:pr is:merged in:title,body,comments"
        var browser = URLComponents()
        browser.scheme = "https"
        browser.host = "github.com"
        browser.path = pullNumber.map { "/\(repository)/pull/\($0)" } ?? "/\(repository)/pulls"
        if pullNumber == nil { browser.queryItems = [.init(name: "q", value: githubQuery)] }
        do {
            if let pullNumber {
                let item: PullRequest = try await GitHub.read("/repos/\(repository)/pulls/\(pullNumber)")
                let remote = item.merged_at == nil ? [] : [item.evidence]
                let notice = remote.isEmpty ? "That pull request has no recorded merge." : nil
                return DecisionResults(evidence: remote + local, repository: repository, notice: notice,
                    githubSearchURL: browser.url)
            }
            let response: SearchResponse = try await GitHub.read("/search/issues", query: [
                .init(name: "q", value: "repo:\(repository) " + githubQuery),
                .init(name: "per_page", value: "15")
            ])
            return DecisionResults(evidence: response.items.map(\.evidence) + local, repository: repository,
                notice: response.incomplete_results ? "GitHub returned partial search results." : nil,
                githubSearchURL: browser.url)
        } catch {
            if Task.isCancelled { return DecisionResults(evidence: []) }
            return DecisionResults(evidence: local, repository: repository, notice: error.localizedDescription,
                githubSearchURL: browser.url)
        }
    }

    static func discussion(repository: String, number: Int) async -> ([DecisionEvidence], String?) {
        let root = "/repos/\(repository)"
        async let thread = comments(root + "/issues/\(number)/comments")
        async let reviews = comments(root + "/pulls/\(number)/comments")
        async let summaries = comments(root + "/pulls/\(number)/reviews")
        let responses = await [thread, reviews, summaries]
        let evidence = responses.flatMap { $0.0 }.sorted { $0.date > $1.date }
        return (evidence, responses.compactMap { $0.1 }.first)
    }

    private static func comments(_ path: String) async -> ([DecisionEvidence], String?) {
        do {
            let items: [Comment] = try await GitHub.read(path, query: [.init(name: "per_page", value: "30")])
            return (items.compactMap(\.evidence), nil)
        } catch { return ([], error.localizedDescription) }
    }

    private struct SearchResponse: Decodable {
        let items: [PullRequest]
        let incomplete_results: Bool
    }

    private struct PullRequest: Decodable {
        let number: Int
        let title: String
        let body: String?
        let html_url: URL
        let closed_at: String?
        let merged_at: String?

        var evidence: DecisionEvidence {
            DecisionEvidence(id: "pr-\(number)", title: title, body: body ?? "",
                date: String((merged_at ?? closed_at ?? "").prefix(10)), kind: "Merged PR #\(number)",
                url: GitHub.evidenceURL(html_url), pullRequest: number)
        }
    }

    private struct Comment: Decodable {
        struct Author: Decodable { let login: String }
        let id: Int
        let body: String?
        let user: Author?
        let html_url: URL?
        let created_at: String?
        let submitted_at: String?

        var evidence: DecisionEvidence? {
            guard let body, !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            let url = html_url.flatMap(GitHub.evidenceURL)
            return DecisionEvidence(id: url?.absoluteString ?? "comment-\(id)", title: user?.login ?? "GitHub contributor",
                body: body, date: String((created_at ?? submitted_at ?? "").prefix(10)), kind: "Discussion",
                url: url, pullRequest: nil)
        }
    }

    private enum GitHub {
        struct Unavailable: LocalizedError {
            var errorDescription: String? {
                "GitHub did not return results in the app. Open the search in your browser or use local Git. Private pull requests in the app need a signed-in GitHub CLI."
            }
        }

        static func evidenceURL(_ url: URL) -> URL? {
            url.scheme == "https" && url.host == "github.com" ? url : nil
        }

        static func read<T: Decodable>(_ path: String, query: [URLQueryItem] = []) async throws -> T {
            var components = URLComponents()
            components.scheme = "https"
            components.host = "api.github.com"
            components.path = path
            if !query.isEmpty { components.queryItems = query }
            guard let url = components.url else { throw Unavailable() }
            var request = URLRequest(url: url, timeoutInterval: 10)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
            request.setValue("Handoff-Desk", forHTTPHeaderField: "User-Agent")
            do {
                let (data, response) = try await URLSession.shared.data(for: request)
                if let http = response as? HTTPURLResponse, http.statusCode == 200 {
                    return try JSONDecoder().decode(T.self, from: data)
                }
            } catch { try Task.checkCancellation() }
            try Task.checkCancellation()
            if let data = commandData(endpoint: components.percentEncodedPath + (components.percentEncodedQuery.map { "?" + $0 } ?? "")) {
                return try JSONDecoder().decode(T.self, from: data)
            }
            throw Unavailable()
        }

        private static func commandData(endpoint: String) -> Data? {
            let userExecutable = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent(".local/bin/gh").path
            let executable = ["/opt/homebrew/bin/gh", "/usr/local/bin/gh", "/opt/local/bin/gh", userExecutable]
                .first(where: FileManager.default.isExecutableFile(atPath:))
            guard let executable else { return nil }
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = ["api", "--hostname", "github.com", "--method", "GET", endpoint]
            process.standardError = FileHandle.nullDevice
            process.standardInput = FileHandle.nullDevice
            var environment = ProcessInfo.processInfo.environment
            environment["GH_PROMPT_DISABLED"] = "1"
            process.environment = environment
            let pipe = Pipe()
            process.standardOutput = pipe
            do { try process.run() } catch { return nil }
            let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 12, execute: timeout)
            defer { timeout.cancel() }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return process.terminationStatus == 0 ? data : nil
        }
    }
}
