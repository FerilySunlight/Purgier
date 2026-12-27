import Darwin
import Foundation

/// Reads names, sizes and dates from disk for the file index. It never opens a
/// file, follows a link or changes anything.
nonisolated enum FolderReader {
    /// Keeps the calling thread from downloading folders that exist only in
    /// iCloud or another cloud drive: listing one would fetch it.
    static func leaveCloudFoldersAlone() {
        setiopolicy_np(
            IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES,
            IOPOL_SCOPE_THREAD,
            IOPOL_MATERIALIZE_DATALESS_FILES_OFF
        )
    }

    /// What is directly in a folder, or nil when it can't be read.
    static func contents(of path: String, buffer: UnsafeMutableRawBufferPointer) -> [FileEntry]? {
        let folder = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard folder >= 0 else { return nil }
        defer { close(folder) }

        var wanted = attrlist()
        wanted.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        wanted.commonattr = attrgroup_t(ATTR_CMN_RETURNED_ATTRS) | attrgroup_t(ATTR_CMN_NAME)
            | attrgroup_t(ATTR_CMN_OBJTYPE) | attrgroup_t(ATTR_CMN_MODTIME)
        wanted.fileattr = attrgroup_t(ATTR_FILE_DATALENGTH)

        var entries: [FileEntry] = []
        while true {
            let count = getattrlistbulk(folder, &wanted, buffer.baseAddress!, buffer.count, 0)
            if count < 0 { return nil }
            if count == 0 { return entries }
            var record = UnsafeRawPointer(buffer.baseAddress!)
            for _ in 0 ..< count {
                if let entry = entry(at: record) { entries.append(entry) }
                record += Int(record.loadUnaligned(as: UInt32.self))
            }
        }
    }

    /// Attributes come in the order of their bits, and only the ones in the
    /// returned set are there.
    private static func entry(at record: UnsafeRawPointer) -> FileEntry? {
        let returned = record.loadUnaligned(fromByteOffset: 4, as: attribute_set_t.self)
        var field = record + 4 + MemoryLayout<attribute_set_t>.size
        guard returned.commonattr & attrgroup_t(ATTR_CMN_NAME) != 0 else { return nil }
        let reference = field.loadUnaligned(as: attrreference_t.self)
        let name = UnsafeRawBufferPointer(
            start: field + Int(reference.attr_dataoffset),
            count: max(0, Int(reference.attr_length) - 1)
        )
        field += MemoryLayout<attrreference_t>.size
        var entry = FileEntry(name: Array(name), isFolder: false, size: 0, modified: 0)
        if returned.commonattr & attrgroup_t(ATTR_CMN_OBJTYPE) != 0 {
            entry.isFolder = field.loadUnaligned(as: UInt32.self) == 2 // VDIR
            field += 4
        }
        if returned.commonattr & attrgroup_t(ATTR_CMN_MODTIME) != 0 {
            entry.modified = nanoseconds(field.loadUnaligned(as: timespec.self))
            field += MemoryLayout<timespec>.size
        }
        if returned.fileattr & attrgroup_t(ATTR_FILE_DATALENGTH) != 0 {
            entry.size = field.loadUnaligned(as: Int64.self)
        }
        return entry
    }

    /// One file or folder, or nil when nothing by that exact name is there.
    ///
    /// Most disks ignore case, so after `Photo.png` becomes `photo.png` the old
    /// path still answers. The name on disk tells the two apart.
    static func entry(atPath path: String) -> FileEntry? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        let name = path.utf8.split(separator: UInt8(ascii: "/")).last.map(Array.init) ?? []
        if let onDisk = nameOnDisk(path), onDisk != name,
           String(decoding: onDisk, as: UTF8.self).lowercased() == String(decoding: name, as: UTF8.self).lowercased() {
            return nil
        }
        let isFolder = info.st_mode & S_IFMT == S_IFDIR
        return FileEntry(
            name: name,
            isFolder: isFolder,
            size: isFolder ? 0 : info.st_size,
            modified: nanoseconds(info.st_mtimespec)
        )
    }

    private static func nameOnDisk(_ path: String) -> [UInt8]? {
        var wanted = attrlist()
        wanted.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        wanted.commonattr = attrgroup_t(ATTR_CMN_NAME)
        return withUnsafeTemporaryAllocation(byteCount: 1200, alignment: 8) { buffer in
            guard getattrlist(path, &wanted, buffer.baseAddress!, buffer.count, UInt32(FSOPT_NOFOLLOW)) == 0 else { return nil }
            let field = UnsafeRawPointer(buffer.baseAddress!) + 4
            let reference = field.loadUnaligned(as: attrreference_t.self)
            guard reference.attr_length > 1 else { return nil }
            return Array(UnsafeRawBufferPointer(
                start: field + Int(reference.attr_dataoffset),
                count: Int(reference.attr_length) - 1
            ))
        }
    }

    /// A damaged date can be too far off for nanoseconds.
    private static func nanoseconds(_ time: timespec) -> Int64 {
        let (seconds, overflow) = Int64(time.tv_sec).multipliedReportingOverflow(by: 1_000_000_000)
        return overflow ? (time.tv_sec < 0 ? .min : .max) : seconds.addingReportingOverflow(Int64(time.tv_nsec)).partialValue
    }
}
