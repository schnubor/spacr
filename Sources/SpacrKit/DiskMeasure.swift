import Foundation
import Synchronization

public struct Measurement: Sendable, Hashable {
    /// Bytes the tree occupies.
    public var allocated: Int64 = 0
    /// Bytes that come back when the tree is deleted. Lower than `allocated` when files share
    /// their data with copies elsewhere, as pnpm, bun and uv do.
    public var reclaimable: Int64 = 0
    /// Folders macOS would not let us read.
    public var unreadable: Int = 0

    public init(allocated: Int64 = 0, reclaimable: Int64 = 0, unreadable: Int = 0) {
        self.allocated = allocated
        self.reclaimable = reclaimable
        self.unreadable = unreadable
    }
}

public enum DiskMeasure {
    /// Measures many files and folders in one parallel walk, roughly in the given order.
    /// `onFinish` is called from a background thread as each one completes.
    public static func measure(
        _ paths: [String],
        onFinish: @escaping @Sendable (Int, Measurement) -> Void = { _, _ in }
    ) async -> [Measurement] {
        let tallies = paths.map { _ in Tally() }
        var roots: [FileWalker<Int>.Node] = []

        for (index, path) in paths.enumerated() {
            var info = stat()
            guard lstat(path, &info) == 0 else {
                onFinish(index, Measurement())
                continue
            }
            if info.st_mode & S_IFMT == S_IFDIR {
                roots.append(.init(path: path, context: index))
            } else {
                let bytes = Int64(info.st_blocks) * 512
                let result = Measurement(allocated: bytes, reclaimable: info.st_nlink > 1 ? 0 : bytes)
                tallies[index].set(result)
                onFinish(index, result)
            }
        }

        // The walker takes the last entry first.
        await FileWalker<Int>().walk(roots.reversed()) { node, result in
            let step = tallies[node.context].visit(node.path, result)
            if let finished = step.finished { onFinish(node.context, finished) }
            return step.children.map { .init(path: $0, context: node.context) }
        }
        return tallies.map(\.result)
    }

    /// Running total for one measured tree. Feed it every directory of the tree, in any order.
    final class Tally: Sendable {
        struct Step {
            /// Subdirectories to visit next.
            var children: [String]
            /// The result, once the last directory is in.
            var finished: Measurement?
        }

        private struct Stream { var seen: UInt32; var total: UInt32; var bytes: Int64 }
        private struct State {
            var pending = 1
            var measurement = Measurement()
            var linked: [UInt64: Stream] = [:]
            var linkedClones: [UInt64: (cloneID: UInt64, cloneCount: UInt32)] = [:]
            var cloned: [UInt64: Stream] = [:]
        }
        private let state = Mutex(State())

        var result: Measurement { state.withLock { $0.measurement } }
        func set(_ measurement: Measurement) { state.withLock { $0.measurement = measurement } }

        func visit(_ path: String, _ result: Result<[FileEntry], ReadError>) -> Step {
            guard case .success(let entries) = result else {
                return Step(children: [], finished: add(files: [], subdirectories: 0, unreadable: 1))
            }
            let children = entries
                .filter { $0.kind == .directory && !$0.isMountPoint }
                .map { path + "/" + $0.name }
            let files = entries.filter { $0.kind != .directory }
            return Step(children: children, finished: add(files: files, subdirectories: children.count, unreadable: 0))
        }

        private func add(files: [FileEntry], subdirectories: Int, unreadable: Int) -> Measurement? {
            state.withLock { state in
                state.measurement.unreadable += unreadable
                for file in files {
                    if file.hardLinks > 1 {
                        let known = state.linked[file.fileID]
                        if known == nil {
                            state.measurement.allocated += file.allocated
                            state.linkedClones[file.fileID] = (file.cloneID, file.cloneCount)
                        }
                        state.linked[file.fileID] = Stream(
                            seen: (known?.seen ?? 0) + 1, total: file.hardLinks, bytes: file.allocated)
                    } else {
                        Self.count(file.allocated, file.cloneID, file.cloneCount, in: &state, isNew: true)
                    }
                }
                state.pending += subdirectories - 1
                guard state.pending == 0 else { return nil }

                // Hard-linked data is only freed if every link to it is inside this tree.
                for (fileID, stream) in state.linked where stream.seen >= stream.total {
                    let clone = state.linkedClones[fileID] ?? (0, 0)
                    Self.count(stream.bytes, clone.cloneID, clone.cloneCount, in: &state, isNew: false)
                }
                // The same goes for clones. A complete set frees its shared data once.
                for stream in state.cloned.values {
                    state.measurement.allocated += stream.bytes
                    if stream.seen >= stream.total { state.measurement.reclaimable += stream.bytes }
                }
                state.linked = [:]
                state.linkedClones = [:]
                state.cloned = [:]
                return state.measurement
            }
        }

        private static func count(
            _ bytes: Int64, _ cloneID: UInt64, _ cloneCount: UInt32, in state: inout State, isNew: Bool
        ) {
            if cloneCount > 1 {
                let seen = state.cloned[cloneID]?.seen ?? 0
                state.cloned[cloneID] = Stream(seen: seen + 1, total: cloneCount, bytes: bytes)
                if !isNew { state.measurement.allocated -= bytes }
            } else {
                if isNew { state.measurement.allocated += bytes }
                state.measurement.reclaimable += bytes
            }
        }
    }
}
