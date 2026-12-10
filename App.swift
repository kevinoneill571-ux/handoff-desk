import AppKit
import ServiceManagement
import SwiftUI

@MainActor
final class Desk: ObservableObject {
    @Published var state = MonitorState()
    @Published var issues: [String] = []
    @Published var busy = false
    @Published var status = ""
    @Published var lastScan: Date?
    @Published var launchAtLogin = SMAppService.mainApp.status == .enabled
    let store: StateStore
    private var persistentError = false

    init(store: StateStore) {
        self.store = store
        do { state = try store.load() }
        catch {
            persistentError = true
            status = "Couldn’t open saved handoffs. The existing data was preserved."
        }
        Task { await monitor() }
    }

    func scan(flush: Bool = false) async {
        guard !busy, !persistentError else { return }
        busy = true
        defer { busy = false }
        let starting = state
        let store = self.store
        let result = await Task.detached(priority: .utility) {
            var next = starting
            let issues = Monitor.scan(&next, flush: flush)
            do { if next != starting { try store.save(next) } }
            catch { return (starting, ["Couldn’t save scan results. " + error.localizedDescription]) }
            return (next, issues)
        }.value
        state = result.0
        issues = result.1
        lastScan = .now
    }

    func monitor() async {
        while !Task.isCancelled {
            await scan()
            do { try await Task.sleep(for: .seconds(10)) }
            catch { return }
        }
    }

    func add(discover: Bool) {
        guard !busy, !persistentError else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Watch"
        panel.message = discover ? "Choose folders that contain your projects." : "Choose the project folders to watch."
        guard panel.runModal() == .OK else { return }
        var next = state
        for url in panel.urls {
            let canonical = url.resolvingSymlinksInPath().standardizedFileURL
            let path = canonical.path
            guard !["/", "/Volumes", "/Users", FileManager.default.homeDirectoryForCurrentUser.path].contains(path) else {
                status = "Choose a specific project folder or collection."
                continue
            }
            if let index = next.folders.firstIndex(where: { $0.path == path }) {
                if next.folders[index].discover == discover { continue }
                next.folders[index].discover = discover
                next.initialized.remove(path)
            } else {
                next.folders.append(.init(path: path, name: canonical.lastPathComponent, discover: discover))
            }
        }
        if save(next) { Task { await scan() } }
    }

    func remove(_ folder: WatchFolder) {
        guard !busy, !persistentError else { return }
        var next = state
        next.folders.removeAll { $0.id == folder.id }
        next.initialized.remove(folder.id)
        next.projects = next.projects.filter { path, _ in
            next.folders.contains { path == $0.path || ($0.discover && path.hasPrefix($0.path + "/")) }
        }
        _ = save(next)
    }

    private func save(_ next: MonitorState) -> Bool {
        do { try store.save(next); state = next; return true }
        catch { status = error.localizedDescription; return false }
    }

    func setLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
            let loginStatus = SMAppService.mainApp.status
            launchAtLogin = loginStatus == .enabled
            if loginStatus == .requiresApproval {
                status = "Enable Handoff Desk under Login Items in System Settings."
                SMAppService.openSystemSettingsLoginItems()
            }
        } catch { status = error.localizedDescription }
    }

    func export(_ brief: Brief) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = brief.project.replacingOccurrences(of: "/", with: "-") + "-handoff.md"
        panel.prompt = "Export"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try brief.markdown.write(to: url, atomically: true, encoding: .utf8) }
        catch { status = error.localizedDescription }
    }
}

enum Page: String, CaseIterable {
    case briefs = "Handoff briefs"
    case decisions = "Decision Finder"
    case folders = "Watched folders"

    var icon: String {
        switch self {
        case .briefs: "doc.text"
        case .decisions: "text.magnifyingglass"
        case .folders: "folder"
        }
    }
}

struct DeskView: View {
    @ObservedObject var desk: Desk
    @StateObject private var decisionFinder = DecisionFinder()
    @State private var page: Page = .briefs
    @State private var selected: UUID?
    @State private var query = ""
    @State private var copied = false
    @Environment(\.colorScheme) private var colorScheme

    private var tint: Color { colorScheme == .dark ? Color(red: 0.53, green: 0.84, blue: 0.76) : Color(red: 0.10, green: 0.40, blue: 0.35) }
    private var surface: Color { Color(nsColor: .controlBackgroundColor) }
    private var brief: Brief? { filtered.first(where: { $0.id == selected }) ?? filtered.first }
    private var pending: Int { desk.state.projects.values.filter(\.pending).count }
    private var filtered: [Brief] {
        guard !query.isEmpty else { return desk.state.briefs }
        return desk.state.briefs.filter {
            [$0.project, $0.title, $0.source, $0.summary].contains { $0.localizedCaseInsensitiveContains(query) }
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            VStack(alignment: .leading, spacing: 0) {
                header
                Divider()
                switch page {
                case .briefs: inbox
                case .folders: folders
                case .decisions:
                    DecisionFinderView(finder: decisionFinder,
                        projects: desk.state.projects.values.filter { $0.observed.head != nil }
                            .sorted { ($0.name.lowercased(), $0.path) < ($1.name.lowercased(), $1.path) },
                        tint: tint)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(minWidth: 870, minHeight: 550)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            desk.launchAtLogin = SMAppService.mainApp.status == .enabled
        }
        .alert("Handoff Desk", isPresented: Binding(get: { !desk.status.isEmpty }, set: { if !$0 { desk.status = "" } })) {
            Button("OK", role: .cancel) { desk.status = "" }
        } message: { Text(desk.status) }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 24) {
            HStack(spacing: 10) {
                Image(systemName: "doc.on.doc")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 34, height: 34)
                    .background(Color(red: 0.10, green: 0.38, blue: 0.33), in: RoundedRectangle(cornerRadius: 9))
                Text("Handoff Desk").font(.system(size: 16, weight: .semibold))
            }
            VStack(spacing: 5) {
                ForEach(Page.allCases, id: \.self) { item in
                    Button { page = item } label: {
                        Label(item.rawValue, systemImage: item.icon)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 9)
                            .foregroundStyle(page == item ? tint : .secondary)
                            .background(page == item ? tint.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 7))
                    }
                    .buttonStyle(.plain)
                }
            }
            Spacer()
            VStack(alignment: .leading, spacing: 7) {
                Label(desk.busy ? "Scanning…" : (desk.lastScan == nil ? "Starting monitor" : "Monitoring"), systemImage: desk.busy ? "arrow.triangle.2.circlepath" : "circle.fill")
                    .foregroundStyle(tint).font(.caption.weight(.semibold))
                Text(pending > 0 ? "\(pending) waiting for edits to settle" : "\(desk.state.projects.count) project folders found")
                    .foregroundStyle(.secondary).font(.caption)
            }
        }
        .padding(17)
        .padding(.top, 10)
        .frame(width: 187)
        .background(.regularMaterial)
    }

    private var header: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 5) {
                Text(page.rawValue).font(.system(size: 26, weight: .semibold))
                Group {
                    switch page {
                    case .briefs: Text("A record of what changed and what to pick up next.")
                    case .folders: Text("Project changes are recorded locally, whichever tool made them.")
                    case .decisions: Text("Trace a decision back to its commits, merged pull requests, and discussion.")
                    }
                }
                .font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer(minLength: 20)
            if page == .folders {
                Menu("Add folder") {
                    Button("Watch one or more projects…") { desk.add(discover: false) }
                    Button("Discover projects in a folder…") { desk.add(discover: true) }
                }.disabled(desk.busy)
            }
            if page != .decisions {
                Button {
                    Task { await desk.scan(flush: true) }
                } label: { Label("Scan now", systemImage: "arrow.clockwise") }
                    .disabled(desk.busy)
            }
        }
        .padding(.horizontal, 25)
        .padding(.vertical, 19)
    }

    private var inbox: some View {
        Group {
            if desk.state.briefs.isEmpty {
                VStack(spacing: 13) {
                    Image(systemName: "doc.text.magnifyingglass")
                        .font(.system(size: 29, weight: .light))
                        .foregroundStyle(tint)
                        .frame(width: 62, height: 62)
                        .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 16))
                    Text("No briefs yet").font(.title2.weight(.semibold))
                    Text("Handoff Desk takes a baseline of your existing projects.\nThe first brief appears after it detects a change.")
                        .multilineTextAlignment(.center).foregroundStyle(.secondary)
                    Button("View watched folders") { page = .folders }.padding(.top, 4)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack(spacing: 0) {
                    VStack(alignment: .leading, spacing: 10) {
                        TextField("Search briefs", text: $query)
                        ScrollView {
                            LazyVStack(spacing: 5) {
                                ForEach(filtered) { item in
                                    Button {
                                        selected = item.id
                                        copied = false
                                    } label: {
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(item.project).font(.subheadline.weight(.semibold)).lineLimit(1)
                                            Text(item.title).foregroundStyle(.secondary).lineLimit(1)
                                            Text(item.date.formatted(date: .abbreviated, time: .shortened))
                                                .font(.caption).foregroundStyle(.secondary)
                                        }
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(9)
                                        .background(brief?.id == item.id ? tint.opacity(0.13) : .clear, in: RoundedRectangle(cornerRadius: 7))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                    .padding(13)
                    .frame(width: 209)
                    Divider()
                    if let brief { detail(brief) }
                    else { Text("No matching briefs").foregroundStyle(.secondary).frame(maxWidth: .infinity) }
                }
            }
        }
    }

    private func detail(_ brief: Brief) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 7) {
                    Text(brief.title).font(.title2.weight(.semibold))
                    Text("\(brief.project)  ·  \(brief.source)").foregroundStyle(.secondary)
                    Text(brief.summary).textSelection(.enabled).padding(.top, 4)
                    HStack {
                        Button(copied ? "Copied" : "Copy Markdown") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(brief.markdown, forType: .string)
                            copied = true
                        }
                        Button("Export…") { desk.export(brief) }
                        Button("Open project") { NSWorkspace.shared.open(Monitor.folderURL(brief.path)) }
                    }
                    .controlSize(.small)
                }
                if !brief.commits.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Commits").font(.headline)
                        ForEach(Array(brief.commits.enumerated()), id: \.offset) { _, line in Text(line).textSelection(.enabled) }
                    }
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text("Handoff").font(.headline)
                    ForEach(brief.handoff, id: \.self) { Text($0).textSelection(.enabled) }
                }
                if !brief.changes.isEmpty {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Changed files").font(.headline)
                        ForEach(brief.changes) { change in
                            HStack(alignment: .top) {
                                Text(change.kind).font(.caption.weight(.medium)).foregroundStyle(tint)
                                    .frame(width: 55, alignment: .leading)
                                Text(change.path).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(23)
        }
        .onChange(of: brief.id) { copied = false }
    }

    private var folders: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(desk.state.folders) { folder in
                    HStack(spacing: 12) {
                        Image(systemName: folder.discover ? "folder.badge.gearshape" : "folder")
                            .font(.system(size: 16)).foregroundStyle(tint).frame(width: 24)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(folder.name).font(.subheadline.weight(.semibold))
                            Text(folder.path).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                            if desk.issues.contains(folder.name + " is unavailable.") {
                                Text("Unavailable").font(.caption).foregroundStyle(.orange)
                            }
                        }
                        Spacer()
                        Text(folder.discover ? "Discover projects" : "Watch project").font(.caption).foregroundStyle(.secondary)
                        Button { desk.remove(folder) } label: { Image(systemName: "minus.circle") }
                            .help("Remove watch for \(folder.name)").accessibilityLabel("Remove \(folder.name)")
                            .disabled(desk.busy)
                    }
                    .padding(12)
                    .background(surface, in: RoundedRectangle(cornerRadius: 8))
                }
                ForEach(desk.issues.filter { !$0.hasSuffix(" is unavailable.") }, id: \.self) {
                    Text($0).font(.caption).foregroundStyle(.orange)
                }
                Divider().padding(.top, 6)
                Toggle("Open Handoff Desk at login", isOn: Binding(
                    get: { desk.launchAtLogin }, set: desk.setLogin
                ))
                Text("Keep Handoff Desk open to record changes as they happen. It checks for changes that happened while it was closed at the next launch.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(23)
        }
    }
}

@main
struct HandoffDeskApp: App {
    @StateObject private var desk: Desk

    init() {
        let arguments = CommandLine.arguments
        var store = StateStore.standard
        if let index = arguments.firstIndex(of: "--data-dir"), arguments.indices.contains(index + 1) {
            store = .init(directory: Monitor.folderURL(arguments[index + 1]))
        }
        if arguments.contains("--scan") {
            do {
                var state = try store.load()
                let issues = Monitor.scan(&state, flush: arguments.contains("--flush"))
                try store.save(state)
                print("\(state.projects.count) project folders, \(state.briefs.count) briefs")
                for issue in issues { print(issue) }
                exit(0)
            } catch {
                fputs(error.localizedDescription + "\n", stderr)
                exit(1)
            }
        }
        _desk = StateObject(wrappedValue: Desk(store: store))
    }

    var body: some Scene {
        Window("Handoff Desk", id: "main") { DeskView(desk: desk) }
            .defaultSize(width: 1000, height: 640)
            .commands {
                CommandGroup(replacing: .newItem) { }
            }
    }
}
