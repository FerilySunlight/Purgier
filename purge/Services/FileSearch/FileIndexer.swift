import CoreServices
import Foundation

/// Fills the file index and keeps it right while Purge runs.
///
/// It walks the disk once, then macOS names every file that is added, changed,
/// renamed or deleted (FSEvents), and only those are read again. That is why a
/// screenshot a game saves in some folder of its own shows up by itself.
///
/// It only reads names, sizes and dates.
nonisolated final class FileIndexer: @unchecked Sendable {
    let index = FileIndex()
    private let top: String
    private let scope: @Sendable () -> FileIndexScope
    private let latency: TimeInterval
    /// The first walk and single changes happen here, in order.
    private let queue = DispatchQueue(label: "io.github.grazysmash.purgier.file-index", qos: .utility)
    /// Reads folders again whose changes macOS could not name one by one.
    private let rescanQueue = DispatchQueue(label: "io.github.grazysmash.purgier.file-index.rescan", qos: .utility)
    /// Only takes events in. macOS drops events when nobody collects them, and
    /// asks for the disk to be read again, so this never waits for other work.
    private let inbox = DispatchQueue(label: "io.github.grazysmash.purgier.file-index.events", qos: .userInitiated)

    // Only used on `queue`.
    private var stream: FSEventStreamRef?
    private var currentScope = FileIndexScope(skipped: [])
    private let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: 256 * 1024, alignment: 16)
    private var foldersToRescan: Set<String> = []
    private var isRescanning = false
    /// Files that changed during a rescan. It may have listed their folder just
    /// before the change, so they get a second look when it is done.
    private var changedDuringRescan: Set<String> = []

    private let stateLock = NSLock()
    private var isWalkingNow = false
    private var generation = 0
    private var changedPaths: Set<String> = []
    private var lostFolders: Set<String> = []

    /// - Parameter top: the folder to index, as `realpath` spells it.
    init(top: String = "/", latency: TimeInterval = 0.25, scope: @escaping @Sendable () -> FileIndexScope) {
        self.top = top
        self.latency = latency
        self.scope = scope
    }

    deinit {
        if let stream { Self.end(stream) }
        buffer.deallocate()
    }

    /// The first walk is still going, so the list isn't complete.
    var isWalking: Bool { stateLock.withLock { isWalkingNow } }

    /// Reads the disk from the start, also when it already has: after the user
    /// allowed more folders, or when a drive came or went.
    func start() {
        let mine = stateLock.withLock {
            generation += 1
            isWalkingNow = true
            return generation
        }
        queue.async { [self] in
            guard isCurrent(mine) else { return }
            stopWatching()
            // A rescan sees that it is out of date and ends at once.
            rescanQueue.sync {}
            foldersToRescan = []
            changedDuringRescan = []
            currentScope = scope()
            // Before the walk, so nothing that changes during it is missed. What
            // changes meanwhile is looked at once the walk is done.
            startWatching()
            walk(generation: mine)
            stateLock.withLock { if generation == mine { isWalkingNow = false } }
        }
    }

    func stop() {
        stateLock.withLock { generation += 1; isWalkingNow = false }
        queue.async { [self] in
            stopWatching()
            index.removeAll()
        }
    }

    private func isCurrent(_ mine: Int) -> Bool { stateLock.withLock { generation == mine } }

    // MARK: Walking

    private func walk(generation mine: Int) {
        index.removeAll()
        guard let start = makeFolder(top) else { return }
        walk([(top == "/" ? "" : top, start)], generation: mine)
    }

    /// The record for a folder, with the ones above it added as needed.
    private func makeFolder(_ path: String) -> FileIndex.ID? {
        var id = FileIndex.root
        for part in path.utf8.split(separator: UInt8(ascii: "/")) {
            guard let next = index.addContents([FileEntry(name: Array(part), isFolder: true, size: 0, modified: 0)], to: id).first else { return nil }
            id = next
        }
        return id
    }

    private func walk(_ folders: [(path: String, id: FileIndex.ID)], generation mine: Int) {
        let index = index
        readFolders(folders, threads: 6, generation: mine) { folder, entries in
            zip(entries, index.addContents(entries, to: folder.id)).compactMap { entry, id in
                entry.isFolder ? (folder.path + "/" + String(decoding: entry.name, as: UTF8.self), id) : nil
            }
        }
    }

    /// Compares folders with the disk, down to the bottom.
    private func rescan(_ paths: Set<String>, generation mine: Int, scope: FileIndexScope) {
        let index = index
        let folders = paths.map { (path: $0 == "/" ? "" : $0, id: FileIndex.none) }
        readFolders(folders, threads: 3, generation: mine, scope: scope) { folder, entries in
            let found = index.setContents(entries, ofFolder: folder.path)
            return (found.added + found.kept).compactMap { name in
                let path = folder.path + "/" + String(decoding: name, as: UTF8.self)
                // Sealed: macOS changes it only with an update and a restart.
                return path == "/System" ? nil : (path, FileIndex.none)
            }
        }
    }

    /// Lists folders side by side, since most of the time goes to waiting for
    /// the disk. `take` stores what was in one and returns the folders to go on with.
    private func readFolders(
        _ folders: [FolderStack.Folder], threads: Int, generation mine: Int, scope: FileIndexScope? = nil,
        take: @escaping @Sendable (FolderStack.Folder, [FileEntry]) -> [FolderStack.Folder]
    ) {
        let work = FolderStack(folders)
        let scope = scope ?? currentScope
        let group = DispatchGroup()
        for _ in 0 ..< min(threads, ProcessInfo.processInfo.activeProcessorCount) {
            let thread = Thread { [self] in
                defer { group.leave() }
                FolderReader.leaveCloudFoldersAlone()
                let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: 256 * 1024, alignment: 16)
                defer { buffer.deallocate() }
                while let folder = work.next() {
                    var found: [FolderStack.Folder] = []
                    if isCurrent(mine), let entries = FolderReader.contents(of: folder.path.isEmpty ? "/" : folder.path, buffer: buffer) {
                        found = take(folder, entries).filter { !scope.skipped.contains($0.path) }
                    }
                    work.finish(adding: found)
                }
            }
            thread.qualityOfService = .utility
            group.enter()
            thread.start()
        }
        group.wait()
    }

    /// Lists a folder that just turned up, and everything in it.
    private func readNewFolder(_ path: String) {
        var pending = [path]
        while let path = pending.popLast() {
            guard let entries = FolderReader.contents(of: path, buffer: buffer) else { continue }
            let folders = index.setContents(entries, ofFolder: path)
            for name in folders.added + folders.kept {
                let child = path + "/" + String(decoding: name, as: UTF8.self)
                if !currentScope.skipped.contains(child) { pending.append(child) }
            }
        }
    }

    // MARK: Watching

    private func startWatching() {
        var context = FSEventStreamContext(
            version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil
        )
        guard let stream = FSEventStreamCreate(
            kCFAllocatorDefault, fileIndexerCallback, &context, [top] as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow), latency,
            FSEventStreamCreateFlags(
                kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagFileEvents
            )
        ) else { return }
        FSEventStreamSetDispatchQueue(stream, inbox)
        guard FSEventStreamStart(stream) else {
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            return
        }
        self.stream = stream
    }

    private func stopWatching() {
        if let stream { Self.end(stream) }
        stream = nil
    }

    private static func end(_ stream: FSEventStreamRef) {
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }

    /// Notes what changed. One look covers any number of changes to a file.
    func receive(paths: [String], flags: [FSEventStreamEventFlags]) {
        let lost = FSEventStreamEventFlags(
            kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagUserDropped | kFSEventStreamEventFlagKernelDropped
        )
        let wasEmpty = stateLock.withLock {
            let wasEmpty = changedPaths.isEmpty && lostFolders.isEmpty
            for (path, flag) in zip(paths, flags) {
                if flag & lost != 0 { lostFolders.insert(Self.userPath(path)) } else { changedPaths.insert(Self.userPath(path)) }
            }
            return wasEmpty
        }
        if wasEmpty { queue.async { [self] in handleChanges() } }
    }

    private func handleChanges() {
        FolderReader.leaveCloudFoldersAlone()
        let (changed, lost) = stateLock.withLock {
            defer { changedPaths = []; lostFolders = [] }
            return (changedPaths, lostFolders)
        }
        for path in changed where !currentScope.leavesOut(path) {
            look(at: path)
            if isRescanning { changedDuringRescan.insert(path) }
        }
        // An event can name a folder above the one indexed.
        foldersToRescan.formUnion(lost.filter { !currentScope.leavesOut($0) }.map { top.hasPrefix($0) ? top : $0 })
        rescanIfNeeded()
    }

    private func rescanIfNeeded() {
        guard !isRescanning, !foldersToRescan.isEmpty else { return }
        let paths = foldersToRescan.filter { path in
            !foldersToRescan.contains { $0 != path && ($0 == "/" || path.hasPrefix($0 + "/")) }
        }
        foldersToRescan = []
        isRescanning = true
        let mine = stateLock.withLock { generation }, scope = currentScope
        rescanQueue.async { [self] in
            rescan(paths, generation: mine, scope: scope)
            queue.async { [self] in
                isRescanning = false
                let changed = changedDuringRescan
                changedDuringRescan = []
                changed.forEach(look)
                rescanIfNeeded()
            }
        }
    }

    private func look(at path: String) {
        guard path != "/", let slash = path.lastIndex(of: "/") else { return }
        let folder = slash == path.startIndex ? "/" : String(path[..<slash])
        guard let entry = FolderReader.entry(atPath: path) else {
            index.remove(path: path)
            return
        }
        // A new folder may have come with files in it: a move names only the folder.
        if case .added = index.put(entry, inFolder: folder), entry.isFolder {
            readNewFolder(path)
        }
    }

    /// Events can name a file by where its disk is mounted.
    static func userPath(_ path: String) -> String {
        let data = "/System/Volumes/Data"
        var path = path
        if path.hasPrefix(data + "/") { path.removeFirst(data.count) } else if path == data { path = "/" }
        if path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return path
    }
}

private nonisolated func fileIndexerCallback(
    _ stream: ConstFSEventStreamRef, _ info: UnsafeMutableRawPointer?, _ count: Int,
    _ eventPaths: UnsafeMutableRawPointer, _ eventFlags: UnsafePointer<FSEventStreamEventFlags>,
    _ eventIDs: UnsafePointer<FSEventStreamEventId>
) {
    guard let info else { return }
    let paths = Unmanaged<CFArray>.fromOpaque(eventPaths).takeUnretainedValue() as? [String] ?? []
    Unmanaged<FileIndexer>.fromOpaque(info).takeUnretainedValue()
        .receive(paths: paths, flags: (0 ..< count).map { eventFlags[$0] })
}

/// Folders still to list, shared by the walk's threads.
private nonisolated final class FolderStack: @unchecked Sendable {
    typealias Folder = (path: String, id: FileIndex.ID)
    private let condition = NSCondition()
    private var folders: [Folder]
    private var busy = 0

    init(_ folders: [Folder]) { self.folders = folders }

    /// Waits while other threads may still find more. Nil once all is done.
    func next() -> Folder? {
        condition.lock()
        defer { condition.unlock() }
        while folders.isEmpty, busy > 0 { condition.wait() }
        guard let folder = folders.popLast() else { return nil }
        busy += 1
        return folder
    }

    func finish(adding found: [Folder]) {
        condition.lock()
        folders += found
        busy -= 1
        condition.broadcast()
        condition.unlock()
    }
}
