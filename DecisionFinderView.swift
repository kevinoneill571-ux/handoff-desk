import SwiftUI

@MainActor
final class DecisionFinder: ObservableObject {
    @Published var query = ""
    @Published var path = ""
    @Published var includeGitHub = true
    @Published private(set) var results: DecisionResults?
    @Published private(set) var selected: DecisionEvidence?
    @Published private(set) var discussion: [DecisionEvidence] = []
    @Published private(set) var discussionNotice: String?
    @Published private(set) var searching = false
    @Published private(set) var loadingDiscussion = false
    private var searchTask: Task<Void, Never>?
    private var discussionTask: Task<Void, Never>?

    func clear() {
        searchTask?.cancel()
        discussionTask?.cancel()
        results = nil
        selected = nil
        discussion = []
        discussionNotice = nil
        loadingDiscussion = false
        searching = false
    }

    func search() {
        let query = query
        let path = path
        let includeGitHub = includeGitHub
        guard !DecisionSearch.terms(in: query).isEmpty, !path.isEmpty else { return }
        clear()
        searching = true
        searchTask = Task {
            let task = Task.detached(priority: .userInitiated) {
                await DecisionSearch.search(path: path, query: query, includeGitHub: includeGitHub)
            }
            let found = await withTaskCancellationHandler {
                await task.value
            } onCancel: { task.cancel() }
            guard !Task.isCancelled else { return }
            results = found
            searching = false
            if let first = found.evidence.first { select(first) }
        }
    }

    func select(_ evidence: DecisionEvidence) {
        guard selected?.id != evidence.id else { return }
        discussionTask?.cancel()
        selected = evidence
        discussion = []
        discussionNotice = nil
        loadingDiscussion = false
    }

    func loadDiscussion() {
        guard let number = selected?.pullRequest, let repository = results?.repository else { return }
        discussionTask?.cancel()
        loadingDiscussion = true
        discussionNotice = nil
        discussionTask = Task {
            let (items, notice) = await DecisionSearch.discussion(repository: repository, number: number)
            guard !Task.isCancelled else { return }
            discussion = items
            discussionNotice = notice ?? (items.isEmpty ? "This pull request has no discussion comments." : nil)
            loadingDiscussion = false
        }
    }
}

struct DecisionFinderView: View {
    @ObservedObject var finder: DecisionFinder
    let projects: [Project]
    let tint: Color

    var body: some View {
        VStack(spacing: 0) {
            searchBar
            Divider()
            if finder.searching {
                ProgressView("Searching decision history…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let results = finder.results {
                if results.notice != nil || results.githubSearchURL != nil {
                    HStack(spacing: 12) {
                        if let notice = results.notice {
                            Text(notice).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if let url = results.githubSearchURL { Link("Open in GitHub", destination: url) }
                    }
                    .font(.caption)
                    .padding(12)
                    Divider()
                }
                if results.evidence.isEmpty {
                    placeholder("No matching decisions", message: "Try fewer words, a specific term, or a pull request number such as #123.")
                } else {
                    HStack(spacing: 0) {
                        resultList(results.evidence)
                        Divider()
                        if let selected = finder.selected { detail(selected) }
                    }
                }
            } else {
                placeholder(projects.isEmpty ? "No Git projects found" : "Find why a change was made",
                            message: projects.isEmpty ? "Add a watched Git checkout to search its decision history." :
                                "Choose a project and search for a topic, such as “audio latency,” or enter a pull request number.")
            }
        }
        .onChange(of: projects.map(\.path), initial: true) {
            if !projects.contains(where: { $0.path == finder.path }) {
                finder.path = projects.first?.path ?? ""
                finder.clear()
            }
        }
    }

    private var searchBar: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Picker("Project", selection: $finder.path) {
                    if finder.path.isEmpty { Text("Choose a project").tag("") }
                    ForEach(projects) { project in
                        Text("\(project.name) · \(project.source)").tag(project.path)
                    }
                }
                .frame(maxWidth: 380)
                .onChange(of: finder.path) { finder.clear() }
                Spacer()
                Toggle("Include GitHub", isOn: $finder.includeGitHub)
                    .help("Search merged pull requests on GitHub using the selected repository and your keywords.")
                    .onChange(of: finder.includeGitHub) { finder.clear() }
            }
            HStack {
                TextField("Decision topic or pull request number", text: $finder.query)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { finder.search() }
                Button("Search") { finder.search() }
                    .buttonStyle(.borderedProminent)
                    .tint(tint)
                    .disabled(finder.searching || finder.path.isEmpty || DecisionSearch.terms(in: finder.query).isEmpty)
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 14)
    }

    private func resultList(_ results: [DecisionEvidence]) -> some View {
        ScrollView {
            LazyVStack(spacing: 5) {
                ForEach(results) { item in
                    Button { finder.select(item) } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                            Text(item.kind).font(.caption).foregroundStyle(tint)
                            Text(item.date).font(.caption).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(9)
                        .background(finder.selected?.id == item.id ? tint.opacity(0.13) : .clear,
                                    in: RoundedRectangle(cornerRadius: 7))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(12)
        }
        .frame(width: 215)
    }

    private func detail(_ evidence: DecisionEvidence) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(evidence.title).font(.title2.weight(.semibold)).textSelection(.enabled)
                    Text([evidence.kind, evidence.date].filter { !$0.isEmpty }.joined(separator: "  ·  "))
                        .foregroundStyle(.secondary)
                    if let url = evidence.url {
                        Link(evidence.pullRequest == nil ? "Open commit on GitHub" : "Open pull request on GitHub",
                             destination: url)
                    }
                }
                if !evidence.rationale.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Rationale excerpts").font(.headline)
                        ForEach(Array(evidence.rationale.enumerated()), id: \.offset) { _, excerpt in
                            Text(excerpt).textSelection(.enabled)
                        }
                    }
                }
                if !evidence.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(evidence.pullRequest == nil ? "Commit message" : "Pull request description").font(.headline)
                        Text(evidence.body).textSelection(.enabled)
                    }
                }
                if evidence.pullRequest != nil {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Discussion").font(.headline)
                        if finder.loadingDiscussion { ProgressView().controlSize(.small) }
                        else if finder.discussion.isEmpty {
                            Button(finder.discussionNotice == nil ? "Load discussion" : "Reload discussion") {
                                finder.loadDiscussion()
                            }
                        }
                        if let notice = finder.discussionNotice {
                            Text(notice).font(.caption).foregroundStyle(.secondary)
                        }
                        ForEach(finder.discussion) { comment in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text(comment.title).font(.subheadline.weight(.semibold))
                                    Text(comment.date).font(.caption).foregroundStyle(.secondary)
                                    Spacer()
                                    if let url = comment.url { Link("View comment", destination: url) }
                                }
                                Text(comment.body).textSelection(.enabled)
                            }
                            .padding(10)
                            .background(tint.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(23)
        }
        .id(evidence.id)
    }

    private func placeholder(_ title: String, message: String) -> some View {
        VStack(spacing: 11) {
            Image(systemName: "text.magnifyingglass")
                .font(.system(size: 27, weight: .light))
                .foregroundStyle(tint)
            Text(title).font(.title3.weight(.semibold))
            Text(message).multilineTextAlignment(.center).foregroundStyle(.secondary)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
