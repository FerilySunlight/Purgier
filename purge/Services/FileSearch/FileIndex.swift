import Foundation

/// One file or folder as the disk reports it.
nonisolated struct FileEntry: Equatable, Sendable {
    /// UTF-8, exactly as stored on disk.
    var name: [UInt8]
    var isFolder: Bool
    var size: Int64
    /// Nanoseconds since 1970.
    var modified: Int64
}

nonisolated enum FileSearchSort: String, Sendable {
    case name, path, size, modified
}

nonisolated struct FileSearchQuery: Equatable, Sendable {
    var text = ""
    var usesRegex = false
    var matchesPath = false
    var matchesCase = false
    var sort: FileSearchSort = .modified
    var descending = true
    /// Leaves out anything dated at or after this time (nanoseconds since 1970).
    /// A file with a wrong date like 2147 would otherwise always be on top.
    var hidesModifiedFrom: Int64?
}

nonisolated struct FoundFile: Equatable, Sendable {
    let name: String
    let folder: String
    let isFolder: Bool
    let size: Int64
    let modified: Int64

    var path: String { folder == "/" ? "/" + name : folder + "/" + name }
}

nonisolated struct FileSearchPage: Equatable, Sendable {
    var files: [FoundFile] = []
    /// Every match, not only the ones in `files`.
    var total = 0
    var isInvalidPattern = false
}

/// The name, folder, size and date of every file, in memory, so a search reads
/// no disk. This is what the Everything app does on Windows.
///
/// Records sit in parallel arrays and all names in one byte buffer, which keeps
/// an entry at about 55 bytes and lets a search run straight through memory.
/// Each record knows its parent, first child and next sibling, so a path is
/// put together only for the rows shown.
///
/// Every method takes the lock, so any thread may call any of them.
nonisolated final class FileIndex: @unchecked Sendable {
    typealias ID = Int32
    static let none: ID = -1
    static let root: ID = 0

    private static let folderFlag: UInt8 = 1
    private static let deadFlag: UInt8 = 2

    private let lock = NSLock()
    private var names: [UInt8] = []
    private var nameStart: [UInt32] = []
    private var nameLength: [UInt16] = []
    private var parent: [ID] = []
    private var firstChild: [ID] = []
    private var nextSibling: [ID] = []
    private var size: [Int64] = []
    private var modified: [Int64] = []
    private var flags: [UInt8] = []
    /// Records of deleted files, used again for new ones.
    private var free: [ID] = []
    private var wastedNameBytes = 0
    /// Goes up with every change, so a caller can tell whether to search again.
    private var changes = 0

    init() { reset() }

    /// Everything goes but the root folder, `/`.
    func removeAll() {
        lock.withLock { reset() }
    }

    private func reset() {
        names = []; nameStart = [0]; nameLength = [0]; parent = [Self.none]
        firstChild = [Self.none]; nextSibling = [Self.none]
        size = [0]; modified = [0]; flags = [Self.folderFlag]
        free = []; wastedNameBytes = 0; changes += 1
    }

    /// Files and folders, the root left out.
    var count: Int { lock.withLock { flags.count - free.count - 1 } }
    var changeCount: Int { lock.withLock { changes } }

    // MARK: Changing

    /// Adds the contents of a folder that has none yet. Returns the record of
    /// each entry, in order.
    func addContents(_ entries: [FileEntry], to folder: ID) -> [ID] {
        lock.withLock {
            guard isAlive(folder) else { return [] }
            changes += 1
            return entries.map { add($0, to: folder) }
        }
    }

    /// The record at an absolute path, or nil when it isn't indexed.
    func id(atPath path: String) -> ID? {
        lock.withLock { find(path) }
    }

    enum Change: Equatable { case unchanged, updated, added(ID) }

    /// Adds or updates one entry. Nil when its folder isn't indexed. A folder
    /// comes back as `.added` with nothing in it: the caller lists it.
    func put(_ entry: FileEntry, inFolder folder: String) -> Change? {
        lock.withLock {
            guard let parentID = find(folder), flags[Int(parentID)] & Self.folderFlag != 0 else { return nil }
            return put(entry, in: parentID, known: child(entry.name, of: parentID))
        }
    }

    @discardableResult
    func remove(path: String) -> Bool {
        lock.withLock {
            guard let id = find(path), id != Self.root else { return false }
            remove(id)
            compactNamesIfNeeded()
            return true
        }
    }

    /// Makes a folder's direct contents equal to `entries`. Returns the names of
    /// the folders in it that are new, and of the ones that were already there.
    ///
    /// Takes a path and not a record: between reading the disk and this call the
    /// folder may be gone and its record in use for something else.
    func setContents(_ entries: [FileEntry], ofFolder path: String) -> (added: [[UInt8]], kept: [[UInt8]]) {
        lock.withLock {
            guard let folder = find(path), flags[Int(folder)] & Self.folderFlag != 0 else { return ([], []) }
            var known: [[UInt8]: ID] = [:]
            var next = firstChild[Int(folder)]
            while next != Self.none {
                known[nameBytes(next)] = next
                next = nextSibling[Int(next)]
            }
            var added: [[UInt8]] = [], kept: [[UInt8]] = []
            for entry in entries {
                let change = put(entry, in: folder, known: known.removeValue(forKey: entry.name))
                guard entry.isFolder else { continue }
                if case .added = change { added.append(entry.name) } else { kept.append(entry.name) }
            }
            for gone in known.values { remove(gone) }
            compactNamesIfNeeded()
            return (added, kept)
        }
    }

    private func isAlive(_ id: ID) -> Bool {
        id >= 0 && Int(id) < flags.count && flags[Int(id)] & Self.deadFlag == 0
    }

    private func put(_ entry: FileEntry, in folder: ID, known: ID?) -> Change {
        if let known {
            let i = Int(known)
            if (flags[i] & Self.folderFlag != 0) == entry.isFolder {
                guard size[i] != entry.size || modified[i] != entry.modified else { return .unchanged }
                size[i] = entry.size
                modified[i] = entry.modified
                changes += 1
                return .updated
            }
            remove(known) // a file took a folder's place, or the other way round
        }
        changes += 1
        return .added(add(entry, to: folder))
    }

    private func add(_ entry: FileEntry, to folder: ID) -> ID {
        let start = UInt32(names.count)
        names.append(contentsOf: entry.name)
        let length = UInt16(clamping: entry.name.count)
        let flag = entry.isFolder ? Self.folderFlag : 0
        let sibling = firstChild[Int(folder)]
        let id: ID
        if let reused = free.popLast() {
            id = reused
            let i = Int(id)
            nameStart[i] = start; nameLength[i] = length; parent[i] = folder
            firstChild[i] = Self.none; nextSibling[i] = sibling
            size[i] = entry.size; modified[i] = entry.modified; flags[i] = flag
        } else {
            id = ID(flags.count)
            nameStart.append(start); nameLength.append(length); parent.append(folder)
            firstChild.append(Self.none); nextSibling.append(sibling)
            size.append(entry.size); modified.append(entry.modified); flags.append(flag)
        }
        firstChild[Int(folder)] = id
        return id
    }

    /// Takes out a record and everything below it.
    private func remove(_ id: ID) {
        let folder = Int(parent[Int(id)])
        if firstChild[folder] == id {
            firstChild[folder] = nextSibling[Int(id)]
        } else {
            var before = firstChild[folder]
            while before != Self.none, nextSibling[Int(before)] != id { before = nextSibling[Int(before)] }
            if before != Self.none { nextSibling[Int(before)] = nextSibling[Int(id)] }
        }
        var pending = [id]
        while let next = pending.popLast() {
            var child = firstChild[Int(next)]
            while child != Self.none {
                pending.append(child)
                child = nextSibling[Int(child)]
            }
            flags[Int(next)] = Self.deadFlag
            firstChild[Int(next)] = Self.none
            wastedNameBytes += Int(nameLength[Int(next)])
            free.append(next)
        }
        changes += 1
    }

    /// Names of deleted files stay in the buffer until they are a third of it.
    private func compactNamesIfNeeded() {
        guard wastedNameBytes > 4_000_000, wastedNameBytes * 3 > names.count else { return }
        var packed: [UInt8] = []
        packed.reserveCapacity(names.count - wastedNameBytes)
        for i in flags.indices where flags[i] & Self.deadFlag == 0 {
            let start = Int(nameStart[i])
            nameStart[i] = UInt32(packed.count)
            packed.append(contentsOf: names[start ..< start + Int(nameLength[i])])
        }
        names = packed
        wastedNameBytes = 0
    }

    private func nameBytes(_ id: ID) -> [UInt8] {
        let start = Int(nameStart[Int(id)])
        return Array(names[start ..< start + Int(nameLength[Int(id)])])
    }

    private func child(_ name: some Collection<UInt8>, of folder: ID) -> ID? {
        var next = firstChild[Int(folder)]
        while next != Self.none {
            let i = Int(next)
            if Int(nameLength[i]) == name.count {
                let start = Int(nameStart[i])
                if names[start ..< start + name.count].elementsEqual(name) { return next }
            }
            next = nextSibling[i]
        }
        return nil
    }

    private func find(_ path: String) -> ID? {
        var id = Self.root
        for part in path.utf8.split(separator: UInt8(ascii: "/")) {
            guard let next = child(part, of: id) else { return nil }
            id = next
        }
        return id
    }

    // MARK: Searching

    /// The first `limit` matches in the order asked for, and how many there are.
    func search(_ query: FileSearchQuery, limit: Int) -> FileSearchPage {
        guard let matcher = FileNameMatcher(query) else { return FileSearchPage(isInvalidPattern: true) }
        return lock.withLock {
            let folderRank = query.sort == .path ? folderOrder() : []
            return withView { view in
                let order = FileOrder(query: query, view: view, folderRank: folderRank)
                let workers = max(1, min(8, ProcessInfo.processInfo.activeProcessorCount))
                let share = view.count / workers + 1
                let found = UnsafeMutablePointer<(top: [ID], total: Int)>.allocate(capacity: workers)
                found.initialize(repeating: ([], 0), count: workers)
                defer { found.deinitialize(count: workers); found.deallocate() }
                let slots = UncheckedBox(found)
                DispatchQueue.concurrentPerform(iterations: workers) { worker in
                    // From 1: the root itself is never a result.
                    let start = min(view.count, max(1, worker * share))
                    let range = start ..< max(start, min(view.count, (worker + 1) * share))
                    slots.value[worker] = Self.scan(range, view: view, matcher: matcher, query: query, order: order, limit: limit)
                }
                var top: [ID] = [], total = 0
                for worker in 0 ..< workers {
                    top += found[worker].top
                    total += found[worker].total
                }
                top.sort(by: order.isBefore)
                return FileSearchPage(files: top.prefix(limit).map(view.file), total: total)
            }
        }
    }

    /// Keeps only the best `limit` as it goes, so listing every file newest
    /// first never sorts every file.
    private static func scan(
        _ range: Range<Int>, view: FileIndexView, matcher: FileNameMatcher,
        query: FileSearchQuery, order: FileOrder, limit: Int
    ) -> (top: [ID], total: Int) {
        var best: [ID] = [], total = 0
        var worst: ID?
        var scratch: [UInt8] = []
        let room = max(limit * 2, 64)
        best.reserveCapacity(room)
        for i in range where view.flags[i] & deadFlag == 0 {
            if let latest = query.hidesModifiedFrom, view.modified[i] >= latest { continue }
            let id = ID(i)
            guard matcher.matches(id, in: view, scratch: &scratch) else { continue }
            total += 1
            if let worst, !order.isBefore(id, worst) { continue }
            best.append(id)
            if best.count == room {
                best.sort(by: order.isBefore)
                best.removeSubrange(limit...)
                worst = best.last
            }
        }
        return (best, total)
    }

    /// Each folder's place when all folders are sorted by path.
    private func folderOrder() -> [Int64] {
        withView { view in
            var folders: [(ID, [UInt8])] = []
            for i in view.flags.indices where view.flags[i] & (Self.folderFlag | Self.deadFlag) == Self.folderFlag {
                var path: [UInt8] = []
                view.appendPath(ID(i), to: &path)
                for k in path.indices { path[k] = path[k] == UInt8(ascii: "/") ? 0 : FileNameMatcher.lower(path[k]) }
                folders.append((ID(i), path))
            }
            folders.sort { $0.1.lexicographicallyPrecedes($1.1) }
            var rank = [Int64](repeating: 0, count: view.count)
            for (place, folder) in folders.enumerated() { rank[Int(folder.0)] = Int64(place) }
            return rank
        }
    }

    private func withView<T>(_ body: (FileIndexView) -> T) -> T {
        names.withUnsafeBufferPointer { names in
            nameStart.withUnsafeBufferPointer { nameStart in
                nameLength.withUnsafeBufferPointer { nameLength in
                    parent.withUnsafeBufferPointer { parent in
                        size.withUnsafeBufferPointer { size in
                            modified.withUnsafeBufferPointer { modified in
                                flags.withUnsafeBufferPointer { flags in
                                    body(FileIndexView(
                                        names: names, nameStart: nameStart, nameLength: nameLength,
                                        parent: parent, size: size, modified: modified, flags: flags
                                    ))
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

private nonisolated struct UncheckedBox<T>: @unchecked Sendable {
    let value: T
    init(_ value: T) { self.value = value }
}

/// The index's arrays, readable from several threads while the lock is held.
nonisolated struct FileIndexView: @unchecked Sendable {
    let names: UnsafeBufferPointer<UInt8>
    let nameStart: UnsafeBufferPointer<UInt32>
    let nameLength: UnsafeBufferPointer<UInt16>
    let parent: UnsafeBufferPointer<FileIndex.ID>
    let size: UnsafeBufferPointer<Int64>
    let modified: UnsafeBufferPointer<Int64>
    let flags: UnsafeBufferPointer<UInt8>

    var count: Int { flags.count }

    func name(_ id: FileIndex.ID) -> UnsafeBufferPointer<UInt8> {
        let start = Int(nameStart[Int(id)])
        return UnsafeBufferPointer(rebasing: names[start ..< start + Int(nameLength[Int(id)])])
    }

    /// The absolute path; nothing for the root.
    func appendPath(_ id: FileIndex.ID, to path: inout [UInt8]) {
        guard id != FileIndex.root else { return }
        appendPath(parent[Int(id)], to: &path)
        path.append(UInt8(ascii: "/"))
        path.append(contentsOf: name(id))
    }

    func file(_ id: FileIndex.ID) -> FoundFile {
        var folder: [UInt8] = []
        appendPath(parent[Int(id)], to: &folder)
        return FoundFile(
            name: String(decoding: name(id), as: UTF8.self),
            folder: folder.isEmpty ? "/" : String(decoding: folder, as: UTF8.self),
            isFolder: flags[Int(id)] & 1 != 0,
            size: size[Int(id)],
            modified: modified[Int(id)]
        )
    }
}

/// Which of two records comes first.
private nonisolated struct FileOrder: @unchecked Sendable {
    let sort: FileSearchSort
    let descending: Bool
    let view: FileIndexView
    let folderRank: [Int64]

    init(query: FileSearchQuery, view: FileIndexView, folderRank: [Int64]) {
        sort = query.sort
        descending = query.descending
        self.view = view
        self.folderRank = folderRank
    }

    func isBefore(_ a: FileIndex.ID, _ b: FileIndex.ID) -> Bool {
        let order: Int
        switch sort {
        case .modified: order = Self.compare(view.modified[Int(a)], view.modified[Int(b)])
        case .size: order = Self.compare(view.size[Int(a)], view.size[Int(b)])
        case .name: order = compareNames(a, b)
        case .path:
            let folders = Self.compare(folderRank[Int(view.parent[Int(a)])], folderRank[Int(view.parent[Int(b)])])
            order = folders != 0 ? folders : compareNames(a, b)
        }
        // A fixed order for equal rows, or they would trade places at every update.
        guard order != 0 else { return a < b }
        return descending ? order > 0 : order < 0
    }

    private static func compare(_ a: Int64, _ b: Int64) -> Int { a < b ? -1 : a > b ? 1 : 0 }

    private func compareNames(_ a: FileIndex.ID, _ b: FileIndex.ID) -> Int {
        let a = view.name(a), b = view.name(b)
        for i in 0 ..< min(a.count, b.count) {
            let x = FileNameMatcher.lower(a[i]), y = FileNameMatcher.lower(b[i])
            if x != y { return x < y ? -1 : 1 }
        }
        return a.count < b.count ? -1 : a.count > b.count ? 1 : 0
    }
}
