import Foundation
import Synchronization

/// A code project with folders that its tools can generate again.
public struct Project: Identifiable, Sendable, Hashable {
    public var url: URL
    /// The newest change to any source file, so it reflects your work and not a build.
    /// Unknown until the whole project has been looked at.
    public var lastWorkedOn: Date?
    public var artifacts: [ReclaimableItem]

    public var id: String { url.plainPath }
    public var name: String { url.lastPathComponent }
    public var reclaimable: Int64 { artifacts.totalReclaimable }
    /// "node_modules", ".next" and so on, without repeats.
    public var artifactKinds: [String] { Set(artifacts.map(\.name)).sorted() }
}

/// Finds dependency and build folders, and groups them by the project they belong to.
public struct ProjectScanner: Sendable {
    static let minimumSize: Int64 = 1_000_000

    /// A generated folder only counts if a file next to it proves which tool made it.
    /// "build" or "target" alone could be anything.
    private static let rules: [(folder: String, evidence: Set<String>)] = [
        ("node_modules", ["package.json"]),
        (".next", ["package.json"]),
        (".nuxt", ["package.json"]),
        (".turbo", ["package.json"]),
        (".svelte-kit", ["package.json"]),
        (".parcel-cache", ["package.json"]),
        (".angular", ["package.json"]),
        ("target", ["Cargo.toml", "pom.xml"]),
        (".build", ["Package.swift"]),
        ("Pods", ["Podfile"]),
        (".venv", ["pyproject.toml", "requirements.txt", "setup.py"]),
        ("venv", ["pyproject.toml", "requirements.txt", "setup.py"]),
        (".gradle", ["build.gradle", "build.gradle.kts", "settings.gradle", "settings.gradle.kts"]),
        ("build", ["build.gradle", "build.gradle.kts"]),
        (".dart_tool", ["pubspec.yaml"]),
    ]

    /// Files that only exist in code projects.
    static let evidence = rules.reduce(into: Set<String>()) { $0.formUnion($1.evidence) }

    /// Folders where projects commonly live, including where coding agents keep their worktrees.
    private static let commonFolders = [
        "Code", "Developer", "Projects", "Development", "Dev", "Repos", "Repositories", "Source", "src",
        "Sites", "Workspace", "GitHub", "git", "conductor", ".t3/worktrees", ".codex/worktrees", ".cursor/worktrees",
    ]

    public static func defaultRoots(home: URL) -> [URL] {
        var seen: Set<String> = []
        return commonFolders.map { home.appending(path: $0) }.filter { url in
            var isDirectory: ObjCBool = false
            let path = url.plainPath
            return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
                && seen.insert(path.lowercased()).inserted
        }
    }

    private enum Context: Sendable {
        /// Source code, with the project it belongs to once we have found one.
        case source(project: String?)
        case artifact(Artifact)
    }

    private final class Artifact: Sendable {
        let project: String
        let path: String
        let folder: String
        let tally = DiskMeasure.Tally()

        init(project: String, path: String, folder: String) {
            self.project = project
            self.path = path
            self.folder = folder
        }
    }

    private struct Draft: Sendable {
        var artifacts: [ReclaimableItem] = []
        var newestSource: TimeInterval = 0
        /// Source folders found but not looked at yet.
        var pending = 0
    }

    private struct State: Sendable {
        var drafts: [String: Draft] = [:]
        var lastUpdate = ContinuousClock.now
    }

    public init() {}

    /// Large checkouts take minutes, so results arrive through `onUpdate` while the scan runs.
    /// Cancelling the task returns what was found until then.
    @concurrent
    public func scan(
        _ roots: [URL], onUpdate: @escaping @Sendable ([Project]) -> Void = { _ in }
    ) async -> [Project] {
        let state = Mutex(State())
        // The walker takes the last entry first.
        let start = Self.withoutNested(roots).reversed().map {
            FileWalker<Context>.Node(path: $0, context: .source(project: nil))
        }

        await FileWalker<Context>().walk(start) { node, result in
            switch node.context {
            case .source(let project):
                return Self.visitSource(node.path, project: project, result, state)
            case .artifact(let artifact):
                let step = artifact.tally.visit(node.path, result)
                if let size = step.finished, let projects = Self.record(artifact, size, state) { onUpdate(projects) }
                return step.children.map { .init(path: $0, context: node.context) }
            }
        }
        return state.withLock { Self.projects(from: $0.drafts) }
    }

    private static func visitSource(
        _ path: String, project parent: String?, _ result: Result<[FileEntry], ReadError>, _ state: borrowing Mutex<State>
    ) -> [FileWalker<Context>.Node] {
        let entries = (try? result.get()) ?? []
        let names = Set(entries.map(\.name))
        let artifactNames = Set(rules.filter { names.contains($0.folder) && !$0.evidence.isDisjoint(with: names) }.map(\.folder))

        // A repository groups everything inside it. Without one, the first folder with artifacts does.
        var project = names.contains(".git") ? path : parent
        if project == nil, !artifactNames.isEmpty { project = path }

        var sources: [FileWalker<Context>.Node] = []
        var artifacts: [FileWalker<Context>.Node] = []
        var newest: TimeInterval = 0
        for entry in entries {
            let child = path + "/" + entry.name
            switch entry.kind {
            case .directory where artifactNames.contains(entry.name):
                artifacts.append(.init(path: child, context: .artifact(
                    Artifact(project: project ?? path, path: child, folder: entry.name))))
            case .directory where entry.name != ".git" && entry.name != "node_modules" && !entry.isMountPoint:
                sources.append(.init(path: child, context: .source(project: project)))
            case .file where entry.name != ".DS_Store":
                newest = max(newest, entry.modified)
            default: break
            }
        }

        state.withLock { state in
            if let parent, parent != project { state.drafts[parent]?.pending -= 1 }
            guard let project else { return }
            // A project that starts here has no pending entry for this folder yet.
            var draft = state.drafts[project] ?? Draft()
            draft.pending += sources.count - (project == parent ? 1 : 0)
            draft.newestSource = max(draft.newestSource, newest)
            state.drafts[project] = draft
        }
        // Artifacts last, so they are measured first and results show up early.
        return sources + artifacts
    }

    /// Adds a measured artifact. Returns a snapshot when the last one is a while ago.
    private static func record(_ artifact: Artifact, _ size: Measurement, _ state: borrowing Mutex<State>) -> [Project]? {
        guard size.reclaimable >= minimumSize else { return nil }
        let item = ReclaimableItem(
            target: .path(URL(filePath: artifact.path)), name: artifact.folder,
            detail: String(artifact.path.dropFirst(artifact.project.count + 1)), advice: .review, size: size)
        let drafts: [String: Draft]? = state.withLock { state in
            state.drafts[artifact.project, default: Draft()].artifacts.append(item)
            guard state.lastUpdate.duration(to: .now) > .milliseconds(500) else { return nil }
            state.lastUpdate = .now
            return state.drafts
        }
        return drafts.map(projects)
    }

    private static func projects(from drafts: [String: Draft]) -> [Project] {
        drafts.compactMap { path, draft in
            guard !draft.artifacts.isEmpty else { return nil }
            let isComplete = draft.pending == 0 && draft.newestSource > 0
            return Project(
                url: URL(filePath: path),
                lastWorkedOn: isComplete ? Date(timeIntervalSince1970: draft.newestSource) : nil,
                artifacts: draft.artifacts.sorted { $0.size.reclaimable > $1.size.reclaimable })
        }.sorted { $0.reclaimable > $1.reclaimable }
    }

    /// Drops folders that sit inside another one, so nothing is counted twice.
    static func withoutNested(_ roots: [URL]) -> [String] {
        let paths = Set(roots.map(\.plainPath))
        return paths.filter { path in !paths.contains { $0 != path && path.hasPrefix($0 + "/") } }.sorted()
    }
}
