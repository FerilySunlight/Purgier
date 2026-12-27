import Darwin
import Foundation

/// Which folders the file index leaves out.
nonisolated struct FileIndexScope: Equatable, Sendable {
    /// Neither these nor anything in them is read.
    var skipped: Set<String>

    /// Without Full Disk Access the index stays out of everything macOS would
    /// ask the user about, media libraries and other drives included.
    static func current(access: ScanAccess, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> FileIndexScope {
        // The startup disk's parts under /System/Volumes show up a second time
        // at their real places, such as /Users.
        var skipped: Set<String> = ["/dev", "/System/Volumes", "/.vol", "/.nofollow", "/.resolve"]
        for mount in mounts() where mount.path != "/" {
            let isOwnDrive = access == .full && mount.isLocal && mount.path.hasPrefix("/Volumes/")
                && !AppFolders.isTimeMachineDrive(URL(fileURLWithPath: mount.path, isDirectory: true))
            if !isOwnDrive { skipped.insert(mount.path) }
        }
        if access == .limited {
            skipped.insert("/Volumes")
            skipped.formUnion(ProtectedLocations.resolvedRootPaths(home: home))
            skipped.formUnion(["Pictures", "Music", "Movies", ".Trash"].map { home.path + "/" + $0 })
        }
        return FileIndexScope(skipped: skipped)
    }

    /// `path` or a folder above it is left out.
    func leavesOut(_ path: String) -> Bool {
        if skipped.contains(path) { return true }
        return skipped.contains { path.hasPrefix($0) && path.utf8.dropFirst($0.utf8.count).first == UInt8(ascii: "/") }
    }

    /// Reads the kernel's own list, so an unreachable server can't hold it up.
    private static func mounts() -> [(path: String, isLocal: Bool)] {
        var list: UnsafeMutablePointer<statfs>?
        let count = getmntinfo_r_np(&list, MNT_NOWAIT)
        guard count > 0, let list else { return [] }
        defer { free(list) }
        return (0 ..< Int(count)).map { i in
            let path = withUnsafeBytes(of: list[i].f_mntonname) { bytes in
                String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
            }
            return (path, list[i].f_flags & UInt32(MNT_LOCAL) != 0)
        }
    }
}
