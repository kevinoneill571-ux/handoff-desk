import Foundation
import CryptoKit

struct WatchFolder: Codable, Identifiable, Equatable {
    var path: String
    var name: String
    var discover: Bool
    var id: String { path }

    static var defaults: [Self] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return [
            .init(path: home + "/Documents/Codex", name: "Codex workspace", discover: true),
            .init(path: home + "/.codex/worktrees", name: "Codex worktrees", discover: true),
            .init(path: home + "/Library/Application Support/Claude/scratch-workspaces", name: "Claude scratch workspaces", discover: true)
        ]
    }
}

struct FileStamp: Codable, Equatable {
    var modified: Date
    var size: Int64
    var digest: String?
}

struct Snapshot: Codable, Equatable {
    var files: [String: FileStamp]
    var head: String?
    var isPlugin: Bool
    var isProgram: Bool
}

struct Project: Codable, Identifiable, Equatable {
    var path: String
    var name: String
    var source: String
    var observed: Snapshot
    var reported: Snapshot?
    var changedAt: Date
    var id: String { path }
    var pending: Bool { reported != observed }
}

struct FileChange: Codable, Identifiable, Equatable {
    var kind: String
    var path: String
    var id: String { path }
}

struct Brief: Codable, Identifiable, Equatable {
    var id = UUID()
    var project: String
    var path: String
    var source: String
    var date: Date
    var title: String
    var summary: String
    var changes: [FileChange]
    var commits: [String]
    var handoff: [String]

    var markdown: String {
        let dateLine = date.formatted(date: .long, time: .shortened)
        var lines = ["# \(title)", "", "Project: \(project)", "Workspace: \(source)", "Recorded: \(dateLine)", "", summary]
        if !commits.isEmpty {
            lines += ["", "## Commits", ""] + commits.map { "- " + $0 }
        }
        if !changes.isEmpty {
            lines += ["", "## Files", ""] + changes.map { "- \($0.kind) — \($0.path)" }
        }
        lines += ["", "## Handoff", ""] + handoff.map { "- " + $0 }
        return lines.joined(separator: "\n") + "\n"
    }

    init(project: Project, at date: Date) {
        self.project = project.name
        self.path = project.path
        self.source = project.source
        self.date = date
        let current = project.observed
        let previous = project.reported
        let before = previous?.files ?? [:]
        let after = current.files
        changes = Set(before.keys).union(after.keys).sorted().compactMap { path in
            switch (before[path], after[path]) {
            case (nil, .some): .init(kind: "Added", path: path)
            case (.some, nil): .init(kind: "Removed", path: path)
            case let (.some(old), .some(new)) where old != new: .init(kind: "Updated", path: path)
            default: nil
            }
        }
        let headChanged = previous != nil && previous?.head != current.head
        commits = []
        if headChanged, let newHead = current.head {
            if let oldHead = previous?.head {
                commits = Monitor.git(project.path, ["log", "-n", "12", "--format=%h %s", oldHead + ".." + newHead])?
                    .split(separator: "\n").map(String.init) ?? []
            }
            if commits.isEmpty {
                commits = Monitor.git(project.path, ["log", "-1", "--format=%h %s", newHead]).map { [$0] } ?? []
            }
        }
        if current.isPlugin && previous?.isPlugin != true {
            title = "New plugin detected"
        } else if current.isProgram && previous?.isProgram != true {
            title = "New program detected"
        } else if previous == nil {
            title = "New project detected"
        } else {
            title = "Project changes"
        }
        let counts = Dictionary(grouping: changes, by: \.kind).mapValues(\.count)
        let parts = ["Added", "Updated", "Removed"].compactMap { kind in
            counts[kind].map { "\($0) \(kind.lowercased())" }
        }
        var facts = parts.isEmpty ? [] : ["Files: " + parts.joined(separator: ", ") + "."]
        if headChanged { facts.append("Git HEAD moved to " + (current.head.map { String($0.prefix(8)) } ?? "an unavailable revision") + ".") }
        if let first = commits.first {
            facts.append("Latest recorded commit: " + first + ".")
        } else if !changes.isEmpty {
            let relevant = changes.sorted {
                let leftIsCode = Monitor.sourceExtensions.contains(URL(fileURLWithPath: $0.path).pathExtension.lowercased())
                let rightIsCode = Monitor.sourceExtensions.contains(URL(fileURLWithPath: $1.path).pathExtension.lowercased())
                if leftIsCode != rightIsCode { return leftIsCode }
                return $0.path < $1.path
            }.prefix(3).map(\.path)
            facts.append("Files to review first: " + relevant.joined(separator: ", ") + ".")
        }
        if facts.isEmpty { facts.append("A program or plugin bundle was discovered.") }
        summary = facts.joined(separator: " ")
        let testChanges = changes.filter { $0.path.lowercased().contains("test") && $0.kind != "Removed" }
        let docs = changes.contains { $0.path.lowercased().hasPrefix("readme") }
        handoff = []
        if !testChanges.isEmpty {
            let paths = testChanges.prefix(3).map(\.path).joined(separator: ", ")
            handoff.append("Run the affected tests and review \(paths).")
        } else if current.isProgram || current.isPlugin {
            handoff.append("Run the project’s usual build and smoke test before handing it over.")
        }
        if docs { handoff.append("Review the README changes for updated setup or usage instructions.") }
        if changes.contains(where: { $0.kind == "Removed" }) {
            handoff.append("Check references to the removed files.")
        }
        if handoff.isEmpty {
            handoff.append("Review the changed files and record any remaining work before sharing.")
        }
        handoff.append("Build and test results were not captured by the monitor.")
    }
}

struct MonitorState: Codable, Equatable {
    var folders = WatchFolder.defaults
    var projects: [String: Project] = [:]
    var initialized: Set<String> = []
    var briefs: [Brief] = []
}

enum Monitor {
    static let manager = FileManager.default
    static let markers: Set<String> = [
        ".git", ".codex-plugin", "plugin.json", "marketplace.json", "package.json", "pyproject.toml", "Cargo.toml",
        "CMakeLists.txt", "Package.swift", "go.mod", "Makefile", "build.gradle", "pom.xml",
        "requirements.txt", "Gemfile", "composer.json", "index.html"
    ]
    static let sourceExtensions: Set<String> = [
        "swift", "py", "js", "mjs", "ts", "tsx", "jsx", "c", "cc", "cpp", "cxx", "rs", "go", "rb", "sh",
        "java", "kt", "lua", "cs", "html", "php", "maxpat", "amxd"
    ]
    static let bundleExtensions: Set<String> = ["app", "component", "vst", "vst3", "clap", "aaxplugin", "lv2"]
    static let pluginExtensions: Set<String> = bundleExtensions.subtracting(["app"])
    static let ignoredFolders: Set<String> = [
        "node_modules", "vendor", "deps", "juce", "transcripts", "DerivedData", "__pycache__", "target",
        "obj", "cmake-build-debug", "cmake-build-release"
    ]
    static let ignoredFileSuffixes: Set<String> = ["o", "obj", "pyc", "swp", "tmp", "lock"]
    static let resourceKeys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey, .fileSizeKey]
    static let settleTime: TimeInterval = 30

    static func folderURL(_ path: String) -> URL {
        URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
    }

    static func git(_ path: String, _ args: [String]) -> String? {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["--no-pager", "-C", path] + args
        var environment = ProcessInfo.processInfo.environment
        environment["GIT_OPTIONAL_LOCKS"] = "0"
        environment["GIT_TERMINAL_PROMPT"] = "0"
        process.environment = environment
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0,
              let result = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !result.isEmpty else { return nil }
        return result
    }

    static func children(_ url: URL) throws -> [URL] {
        try manager.contentsOfDirectory(at: url, includingPropertiesForKeys: Array(resourceKeys))
    }

    static func isGeneratedFolder(_ name: String) -> Bool {
        name == "build" || name.hasPrefix("build-") || name == "dist"
    }

    static func ignored(_ item: URL, inDiscovery: Bool = false) -> Bool {
        let name = item.lastPathComponent
        if name.hasPrefix(".") && name != ".codex-plugin" && name != ".gitignore" { return true }
        if ignoredFolders.contains(name) { return true }
        if inDiscovery && isGeneratedFolder(name) { return true }
        return ignoredFileSuffixes.contains(item.pathExtension.lowercased()) && name != "Cargo.lock"
    }

    static func roots(_ folder: WatchFolder) throws -> [URL] {
        let root = folderURL(folder.path)
        guard folder.discover else { _ = try children(root); return [root] }
        var projects: [URL] = []
        var unchecked = [(root, 0)]
        while let (directory, depth) = unchecked.popLast() {
            let entries: [URL]
            do { entries = try children(directory) }
            catch { if directory == root { throw error }; continue }
            let names = Set(entries.map(\.lastPathComponent))
            let folderName = directory.lastPathComponent
            let containedCode = entries.contains {
                let ext = $0.pathExtension.lowercased()
                return sourceExtensions.contains(ext) || bundleExtensions.contains(ext)
            }
            if directory != root && (folderName == "outputs" || !names.isDisjoint(with: markers)
                || containedCode || entries.contains(where: { $0.pathExtension == "xcodeproj" })) {
                projects.append(directory)
                continue
            }
            guard depth < 9 else { continue }
            for item in entries where !ignored(item, inDiscovery: true) {
                guard let values = try? item.resourceValues(forKeys: resourceKeys),
                      values.isDirectory == true, values.isSymbolicLink != true else { continue }
                unchecked.append((item, depth + 1))
            }
        }
        return projects
    }

    static func snapshot(_ root: URL, previous: Snapshot?) throws -> Snapshot {
        var files: [String: FileStamp] = [:]
        var isPlugin = false
        var isProgram = false
        let rootItems = try children(root)
        let hasGit = rootItems.contains { $0.lastPathComponent == ".git" }
        var directories = [(rootItems, false)]
        while let (items, inBuild) = directories.popLast() {
            for item in items where !ignored(item) {
                let relative = String(item.path.dropFirst(root.path.count + 1))
                let name = item.lastPathComponent
                let ext = item.pathExtension.lowercased()
                let values = try item.resourceValues(forKeys: resourceKeys)
                guard values.isSymbolicLink != true else { continue }
                if values.isDirectory == true {
                    if bundleExtensions.contains(ext) {
                        if pluginExtensions.contains(ext) { isPlugin = true } else { isProgram = true }
                        let build = inBuild || isGeneratedFolder(name)
                        directories.append((try children(item), build))
                    } else if !inBuild || !["CMakeFiles", "intermediates", "objects", "dependencies", "include", "lib", "logs"].contains(name) {
                        let build = inBuild || isGeneratedFolder(name)
                        directories.append((try children(item), build))
                    }
                } else if values.isRegularFile == true {
                    let insideBundle = relative.split(separator: "/").dropLast().contains {
                        bundleExtensions.contains(URL(fileURLWithPath: String($0)).pathExtension.lowercased())
                    }
                    guard !inBuild || insideBundle || ["zip", "dmg", "pkg", "dll", "exe"].contains(ext) else { continue }
                    if name == "plugin.json" || pluginExtensions.contains(ext) { isPlugin = true }
                    if name == "CMakeLists.txt", !isPlugin, (values.fileSize ?? 0) < 300_000,
                       let manifest = try? String(contentsOf: item, encoding: .utf8),
                       manifest.localizedCaseInsensitiveContains("juce_add_plugin(") {
                        isPlugin = true
                    }
                    if sourceExtensions.contains(ext) || ["package.json", "Package.swift", "Cargo.toml", "CMakeLists.txt"].contains(name) { isProgram = true }
                    let modified = values.contentModificationDate ?? .distantPast
                    let size = Int64(values.fileSize ?? 0)
                    let old = previous?.files[relative]
                    if let old, old.modified == modified, old.size == size {
                        files[relative] = old
                        continue
                    }
                    let digest: String? = size <= 2_000_000
                        ? (try? Data(contentsOf: item)).map {
                            SHA256.hash(data: $0).map { String(format: "%02x", $0) }.joined()
                        } : nil
                    files[relative] = .init(modified: modified, size: size, digest: digest)
                }
            }
        }
        let head = hasGit ? git(root.path, ["rev-parse", "--verify", "HEAD"]) : nil
        return .init(files: files, head: head, isPlugin: isPlugin, isProgram: isProgram)
    }

    static func scan(_ state: inout MonitorState, at date: Date = .now, flush: Bool = false) -> [String] {
        var visited: Set<String> = []
        var available: Set<String> = []
        var issues: [String] = []
        for folder in state.folders.sorted(by: { !$0.discover && $1.discover }) {
            let projects: [URL]
            do { projects = try roots(folder) }
            catch { issues.append(folder.name + " is unavailable."); continue }
            var initialScanComplete = true
            let rootPath = folderURL(folder.path).path
            let retained = folder.discover ? state.projects.values.compactMap { project -> URL? in
                guard project.source == folder.name, project.path.hasPrefix(rootPath + "/") else { return nil }
                var isDirectory: ObjCBool = false
                guard manager.fileExists(atPath: project.path, isDirectory: &isDirectory),
                      isDirectory.boolValue else { return nil }
                return folderURL(project.path)
            } : []
            for url in projects + retained where visited.insert(url.path).inserted {
                let old = state.projects[url.path]
                let current: Snapshot
                do { current = try snapshot(url, previous: old?.observed) }
                catch {
                    issues.append("Couldn’t read " + url.lastPathComponent + ".")
                    initialScanComplete = false
                    continue
                }
                available.insert(url.path)
                if var project = old {
                    project.source = folder.name
                    if project.observed != current {
                        if project.observed.files.mapValues({ $0.digest ?? "\($0.modified)-\($0.size)" })
                            != current.files.mapValues({ $0.digest ?? "\($0.modified)-\($0.size)" })
                            || project.observed.head != current.head
                            || project.observed.isPlugin != current.isPlugin || project.observed.isProgram != current.isProgram {
                            project.changedAt = date
                        }
                        project.observed = current
                    }
                    state.projects[url.path] = project
                } else {
                    let output = url.lastPathComponent == "outputs"
                    let baseline = !state.initialized.contains(folder.id) || current.files.isEmpty
                    state.projects[url.path] = Project(path: url.path,
                        name: output ? url.deletingLastPathComponent().lastPathComponent : url.lastPathComponent,
                        source: folder.name, observed: current, reported: baseline ? current : nil, changedAt: date)
                }
            }
            if initialScanComplete { state.initialized.insert(folder.id) }
        }
        for id in available.sorted() {
            guard var project = state.projects[id], project.pending,
                  flush || date.timeIntervalSince(project.changedAt) >= settleTime else { continue }
            if let prior = project.reported {
                for (path, stamp) in project.observed.files {
                    if let old = prior.files[path], let digest = stamp.digest, digest == old.digest {
                        project.reported?.files[path] = stamp
                    }
                }
            }
            if project.pending && (!project.observed.files.isEmpty || project.reported != nil || project.observed.head != nil) {
                state.briefs.insert(.init(project: project, at: date), at: 0)
            }
            project.reported = project.observed
            state.projects[id] = project
        }
        return issues
    }
}

struct StateStore {
    var directory: URL
    var file: URL { directory.appendingPathComponent("monitor.json") }

    static var standard: Self {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return .init(directory: support.appendingPathComponent("Handoff Desk"))
    }

    func load() throws -> MonitorState {
        guard FileManager.default.fileExists(atPath: file.path) else { return MonitorState() }
        return try JSONDecoder().decode(MonitorState.self, from: Data(contentsOf: file))
    }

    func save(_ state: MonitorState) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(state).write(to: file, options: .atomic)
    }
}
