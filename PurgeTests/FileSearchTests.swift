import CoreServices
import Foundation
import Testing
@testable import Purge

@Suite("File search")
struct FileSearchTests {
    private func file(_ name: String, size: Int64 = 1, modified: Int64 = 1) -> FileEntry {
        FileEntry(name: Array(name.utf8), isFolder: false, size: size, modified: modified)
    }

    private func folder(_ name: String) -> FileEntry {
        FileEntry(name: Array(name.utf8), isFolder: true, size: 0, modified: 0)
    }

    /// /Games/Shots/{shot 1.png, Shot 2.PNG}, /Games/save.dat, /Документы/Отчёт.pdf
    private func sample() -> FileIndex {
        let index = FileIndex()
        let top = index.addContents([folder("Games"), folder("Документы")], to: FileIndex.root)
        let games = index.addContents([folder("Shots"), file("save.dat", size: 50, modified: 30)], to: top[0])
        _ = index.addContents([file("shot 1.png", size: 10, modified: 10), file("Shot 2.PNG", size: 20, modified: 40)], to: games[0])
        _ = index.addContents([file("Отчёт.pdf".decomposedStringWithCanonicalMapping, size: 5, modified: 20)], to: top[1])
        return index
    }

    private func names(_ index: FileIndex, _ query: FileSearchQuery, limit: Int = 100) -> [String] {
        index.search(query, limit: limit).files.map(\.name.precomposedStringWithCanonicalMapping)
    }

    @Test("Nothing typed lists everything, newest first")
    func newestFirst() {
        let page = sample().search(FileSearchQuery(), limit: 3)
        #expect(page.files.map(\.modified) == [40, 30, 20])
        #expect(page.total == 7)
        #expect(page.files[0].path == "/Games/Shots/Shot 2.PNG")
    }

    @Test("Words match in any order and any case", arguments: [
        ("png shot", ["Shot 2.PNG", "shot 1.png"]),
        ("\"shot 1\"", ["shot 1.png"]),
        ("*.png", ["Shot 2.PNG", "shot 1.png"]),
        ("\"shot ?.png\"", ["Shot 2.PNG", "shot 1.png"]),
        ("отчёт", ["Отчёт.pdf"]),
        ("games/shots 2", ["Shot 2.PNG"]),
        ("nothing", [])
    ])
    func words(text: String, expected: [String]) {
        #expect(names(sample(), FileSearchQuery(text: text)) == expected)
    }

    @Test("Match case, match path and regular expressions")
    func options() {
        let index = sample()
        #expect(names(index, FileSearchQuery(text: "Shot", matchesCase: true)) == ["Shot 2.PNG", "Shots"])
        #expect(names(index, FileSearchQuery(text: "shots .png", matchesPath: true)) == ["Shot 2.PNG", "shot 1.png"])
        #expect(names(index, FileSearchQuery(text: "^shot \\d", usesRegex: true)) == ["Shot 2.PNG", "shot 1.png"])
        #expect(index.search(FileSearchQuery(text: "(", usesRegex: true), limit: 5).isInvalidPattern)
    }

    @Test("Sorting by each column")
    func sorting() {
        let index = sample()
        #expect(names(index, FileSearchQuery(text: ".", sort: .size, descending: true)) == ["save.dat", "Shot 2.PNG", "shot 1.png", "Отчёт.pdf"])
        #expect(names(index, FileSearchQuery(text: ".", sort: .name, descending: false)) == ["save.dat", "shot 1.png", "Shot 2.PNG", "Отчёт.pdf"])
        #expect(names(index, FileSearchQuery(text: ".", sort: .path, descending: false)) == ["save.dat", "shot 1.png", "Shot 2.PNG", "Отчёт.pdf"])
    }

    @Test("Future dates can be left out")
    func futureDates() {
        #expect(names(sample(), FileSearchQuery(text: ".", hidesModifiedFrom: 40)) == ["save.dat", "Отчёт.pdf", "shot 1.png"])
    }

    @Test("The best rows are the same whatever the limit")
    func limits() {
        let index = FileIndex()
        let entries = (0 ..< 20_000).map { file("f\($0)", modified: Int64(($0 * 7919) % 20_011)) }
        _ = index.addContents(entries, to: FileIndex.root)
        let all = names(index, FileSearchQuery(), limit: 20_000)
        #expect(all.count == 20_000)
        #expect(names(index, FileSearchQuery(), limit: 150) == Array(all.prefix(150)))
    }

    @Test("Removing a folder removes what is in it, and its records are used again")
    func removing() {
        let index = sample()
        #expect(index.remove(path: "/Games"))
        #expect(index.count == 2)
        #expect(names(index, FileSearchQuery(text: "shot")).isEmpty)
        #expect(index.put(file("new.txt", modified: 99), inFolder: "/Документы") != nil)
        #expect(names(index, FileSearchQuery(), limit: 1) == ["new.txt"])
        #expect(index.count == 3)
        #expect(index.put(file("x"), inFolder: "/Games") == nil)
    }

    @Test("Names survive the buffer being packed")
    func packing() {
        let index = FileIndex()
        let top = index.addContents([folder("old"), folder("kept")], to: FileIndex.root)
        let long = String(repeating: "x", count: 200)
        _ = index.addContents((0 ..< 30_000).map { file("\(long)\($0)") }, to: top[0])
        _ = index.addContents([file("здесь.txt", modified: 5)], to: top[1])
        index.remove(path: "/old")
        #expect(index.search(FileSearchQuery(text: "здесь"), limit: 5).files.map(\.path) == ["/kept/здесь.txt"])
    }

    @Test("A folder left out covers what is in it, not its neighbours")
    func scope() {
        let scope = FileIndexScope(skipped: ["/a/b"])
        #expect(scope.leavesOut("/a/b"))
        #expect(scope.leavesOut("/a/b/c"))
        #expect(!scope.leavesOut("/a/bc"))
        #expect(FileIndexer.userPath("/System/Volumes/Data/Users/x/") == "/Users/x")
    }
}

/// These watch a throwaway folder on the real disk.
@Suite("File index follows the disk", .serialized)
struct FileIndexerTests {
    private final class Folder {
        let path: String
        init() throws {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("FileIndexer-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            let real = realpath(url.path, nil)!
            defer { free(real) }
            path = String(cString: real)
        }
        deinit { try? FileManager.default.removeItem(atPath: path) }

        func write(_ name: String, _ text: String = "x") throws {
            let url = URL(fileURLWithPath: path + "/" + name)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: false, encoding: .utf8)
        }
    }

    private func indexer(_ folder: Folder, skipping: Set<String> = []) async -> FileIndexer {
        let skipped = Set(skipping.map { folder.path + "/" + $0 })
        let indexer = FileIndexer(top: folder.path, latency: 0.05) { FileIndexScope(skipped: skipped) }
        indexer.start()
        #expect(await holds { !indexer.isWalking })
        return indexer
    }

    private func holds(_ condition: () -> Bool) async -> Bool {
        for _ in 0 ..< 200 {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        return condition()
    }

    private func found(_ indexer: FileIndexer, _ text: String) -> [String] {
        indexer.index.search(FileSearchQuery(text: text), limit: 50).files.map(\.name)
    }

    @Test("Walks everything but the folders left out")
    func walk() async throws {
        let folder = try Folder()
        try folder.write("a/b/deep.txt")
        try folder.write("private/secret.txt")
        let indexer = await indexer(folder, skipping: ["private"])
        defer { indexer.stop() }
        #expect(found(indexer, "deep.txt") == ["deep.txt"])
        #expect(found(indexer, "secret.txt").isEmpty)
        try folder.write("private/later.txt")
        try folder.write("a/marker.txt")
        #expect(await holds { found(indexer, "marker.txt").count == 1 })
        #expect(found(indexer, "later.txt").isEmpty)
    }

    @Test("A new file comes up first by itself, and leaves when deleted")
    func live() async throws {
        let folder = try Folder()
        try folder.write("game/old.png")
        let indexer = await indexer(folder)
        defer { indexer.stop() }
        try folder.write("game/screenshots/new shot.png", "12345")
        #expect(await holds { found(indexer, "*.png").first == "new shot.png" })
        #expect(indexer.index.search(FileSearchQuery(text: "new shot"), limit: 1).files.first?.size == 5)
        try folder.write("game/screenshots/new shot.png", "1234567")
        #expect(await holds { indexer.index.search(FileSearchQuery(text: "new shot"), limit: 1).files.first?.size == 7 })
        try FileManager.default.removeItem(atPath: folder.path + "/game/screenshots")
        #expect(await holds { found(indexer, "new shot").isEmpty && found(indexer, "screenshots").isEmpty })
    }

    @Test("Moved folders bring their files, and a change of case is followed")
    func moves() async throws {
        let folder = try Folder()
        let outside = try Folder()
        try folder.write("Name.txt")
        try outside.write("export/render/final.mp4")
        let indexer = await indexer(folder)
        defer { indexer.stop() }
        try FileManager.default.moveItem(atPath: outside.path + "/export", toPath: folder.path + "/export")
        #expect(await holds { found(indexer, "final.mp4").count == 1 })
        #expect(rename(folder.path + "/Name.txt", folder.path + "/name.txt") == 0)
        #expect(await holds { found(indexer, "name.txt") == ["name.txt"] })
    }

    @Test("Starting again keeps no copies")
    func restart() async throws {
        let folder = try Folder()
        try folder.write("one.txt")
        let indexer = await indexer(folder)
        defer { indexer.stop() }
        let count = indexer.index.count
        indexer.start()
        #expect(await holds { !indexer.isWalking })
        #expect(indexer.index.count == count)
    }

    @Test("When macOS lost track, the folder is read again while new files still come in")
    func lostEvents() async throws {
        let folder = try Folder()
        for i in 0 ..< 60 { try folder.write("d\(i)/sub/file\(i).txt") }
        let indexer = await indexer(folder)
        defer { indexer.stop() }
        indexer.index.remove(path: folder.path + "/d7")
        let lost = [FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs)]
        for i in 0 ..< 200 {
            try folder.write("d\(i % 60)/sub/new\(i).log")
            if i.isMultiple(of: 3) { try FileManager.default.removeItem(atPath: folder.path + "/d\(i % 60)/sub/new\(i).log") }
            if i.isMultiple(of: 5) { indexer.receive(paths: [folder.path], flags: lost) }
        }
        #expect(await holds { found(indexer, "file7.txt").count == 1 })
        #expect(await holds { indexer.index.search(FileSearchQuery(text: "new*.log"), limit: 1).total == 133 })
        #expect(indexer.index.search(FileSearchQuery(text: "*.txt"), limit: 1).total == 60)
    }
}
