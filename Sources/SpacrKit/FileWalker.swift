import Darwin
import Foundation
import Synchronization

/// Walks directory trees on several threads. The visitor sees each directory's entries once
/// and returns the subdirectories worth descending into, with whatever context they need.
struct FileWalker<Context: Sendable>: Sendable {
    struct Node: Sendable {
        var path: String
        var context: Context
    }

    typealias Visitor = @Sendable (Node, Result<[FileEntry], ReadError>) -> [Node]

    /// Slower, but hardly noticeable while you work.
    var inBackground = false

    /// Leaves some cores for the rest of the Mac.
    private var workerCount: Int { inBackground ? 2 : max(2, min(8, ProcessInfo.processInfo.activeProcessorCount - 4)) }

    func walk(_ roots: [Node], visit: @escaping Visitor) async {
        let queue = WorkQueue(roots)
        let workerCount = workerCount
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                // The walk blocks its threads, so it stays off Swift's cooperative pool.
                DispatchQueue.global(qos: inBackground ? .utility : .userInitiated).async {
                    _ = Self.neverDownloadCloudFiles
                    DispatchQueue.concurrentPerform(iterations: workerCount) { _ in
                        let reader = DirectoryReader()
                        while let node = queue.next() {
                            queue.finish(adding: visit(node, reader.read(node.path)))
                        }
                    }
                    continuation.resume()
                }
            }
        } onCancel: {
            queue.cancel()
        }
    }

    /// Looking at an iCloud folder must not pull its contents onto a disk that is already full.
    private static var neverDownloadCloudFiles: Int32 {
        setiopolicy_np(
            IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES,
            IOPOL_SCOPE_PROCESS,
            IOPOL_MATERIALIZE_DATALESS_FILES_OFF
        )
    }

    /// `@unchecked`: every access to the mutable state happens under `condition`.
    private final class WorkQueue: @unchecked Sendable {
        private let condition = NSCondition()
        private var nodes: [Node]
        private var active = 0
        private var cancelled = false

        init(_ nodes: [Node]) { self.nodes = nodes }

        func next() -> Node? {
            condition.lock()
            defer { condition.unlock() }
            while nodes.isEmpty, active > 0, !cancelled { condition.wait() }
            guard !cancelled, let node = nodes.popLast() else { return nil }
            active += 1
            return node
        }

        func finish(adding children: [Node]) {
            condition.lock()
            defer { condition.unlock() }
            active -= 1
            nodes.append(contentsOf: children)
            if children.count > 1 || (nodes.isEmpty && active == 0) {
                condition.broadcast()
            } else if children.count == 1 {
                condition.signal()
            }
        }

        func cancel() {
            condition.lock()
            defer { condition.unlock() }
            cancelled = true
            condition.broadcast()
        }
    }
}
