import Darwin
import Foundation

/// One entry of a directory, as reported by `getattrlistbulk`.
struct FileEntry: Sendable {
    enum Kind: Sendable { case file, directory, symlink, other }

    var name: String
    var kind: Kind
    /// Bytes occupied on disk (not the logical length, so sparse and iCloud-only files count correctly).
    var allocated: Int64
    var fileID: UInt64
    var hardLinks: UInt32
    /// Identifies the data stream; APFS clones of the same file share it.
    var cloneID: UInt64
    /// How many files share the whole data stream. 0 or 1 means the data belongs to this file alone.
    var cloneCount: UInt32
    var modified: TimeInterval
    var isMountPoint: Bool
}

struct ReadError: Error, Sendable {
    var code: Int32
    var isPermission: Bool { code == EPERM || code == EACCES }
}

/// Reads whole directories in bulk. Much faster than `FileManager.enumerator`, which matters
/// with `node_modules`-sized trees. Not thread safe: every worker owns one.
final class DirectoryReader {
    private static let bufferSize = 256 * 1024
    private let buffer = UnsafeMutableRawPointer.allocate(byteCount: bufferSize, alignment: 16)

    private enum Attr {
        static let name: UInt32 = 0x0000_0001
        static let objType: UInt32 = 0x0000_0008
        static let modTime: UInt32 = 0x0000_0400
        static let fileID: UInt32 = 0x0200_0000
        static let error: UInt32 = 0x2000_0000
        static let returned: UInt32 = 0x8000_0000
        static let dirMountStatus: UInt32 = 0x0000_0004
        static let fileLinkCount: UInt32 = 0x0000_0001
        static let fileAllocSize: UInt32 = 0x0000_0004
        static let extCloneID: UInt32 = 0x0000_0100
        static let extCloneRefCount: UInt32 = 0x0000_1000
        static let optionExtended: UInt64 = 0x0000_0020
    }

    deinit { buffer.deallocate() }

    func read(_ path: String) -> Result<[FileEntry], ReadError> {
        let fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return .failure(ReadError(code: errno)) }
        defer { close(fd) }

        var request = attrlist()
        request.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        request.commonattr = Attr.returned | Attr.name | Attr.error | Attr.objType | Attr.modTime | Attr.fileID
        request.dirattr = Attr.dirMountStatus
        request.fileattr = Attr.fileLinkCount | Attr.fileAllocSize
        request.forkattr = Attr.extCloneID | Attr.extCloneRefCount

        var entries: [FileEntry] = []
        while true {
            let count = getattrlistbulk(fd, &request, buffer, Self.bufferSize, Attr.optionExtended)
            if count == 0 { return .success(entries) }
            if count < 0 {
                if errno == EINTR { continue }
                return .failure(ReadError(code: errno))
            }
            var record = UnsafeRawPointer(buffer)
            for _ in 0..<count {
                let length = Int(record.loadUnaligned(as: UInt32.self))
                if let entry = Self.parse(record) { entries.append(entry) }
                record += length
            }
        }
    }

    /// Fields are packed in bitmap order, and only the ones flagged in `returned` are present.
    private static func parse(_ record: UnsafeRawPointer) -> FileEntry? {
        var cursor = record + 4
        func take<T: BitwiseCopyable>(_ type: T.Type) -> T {
            defer { cursor += MemoryLayout<T>.size }
            return cursor.loadUnaligned(as: type)
        }

        let common = take(UInt32.self)
        _ = take(UInt32.self) // volume
        let dir = take(UInt32.self)
        let file = take(UInt32.self)
        let ext = take(UInt32.self)

        if common & Attr.error != 0, take(UInt32.self) != 0 { return nil }

        var entry = FileEntry(
            name: "", kind: .other, allocated: 0, fileID: 0, hardLinks: 1,
            cloneID: 0, cloneCount: 0, modified: 0, isMountPoint: false
        )
        guard common & Attr.name != 0 else { return nil }
        let nameBase = cursor
        let nameOffset = Int(take(Int32.self))
        _ = take(UInt32.self)
        entry.name = String(cString: (nameBase + nameOffset).assumingMemoryBound(to: CChar.self))

        if common & Attr.objType != 0 {
            // enum vtype: VREG = 1, VDIR = 2, VLNK = 5
            switch take(UInt32.self) {
            case 1: entry.kind = .file
            case 2: entry.kind = .directory
            case 5: entry.kind = .symlink
            default: entry.kind = .other
            }
        }
        if common & Attr.modTime != 0 {
            entry.modified = TimeInterval(take(Int64.self))
            _ = take(Int64.self) // nanoseconds
        }
        if common & Attr.fileID != 0 { entry.fileID = take(UInt64.self) }
        if dir & Attr.dirMountStatus != 0 { entry.isMountPoint = take(UInt32.self) != 0 }
        if file & Attr.fileLinkCount != 0 { entry.hardLinks = take(UInt32.self) }
        if file & Attr.fileAllocSize != 0 { entry.allocated = take(Int64.self) }
        if ext & Attr.extCloneID != 0 { entry.cloneID = take(UInt64.self) }
        if ext & Attr.extCloneRefCount != 0 { entry.cloneCount = take(UInt32.self) }
        return entry
    }
}
