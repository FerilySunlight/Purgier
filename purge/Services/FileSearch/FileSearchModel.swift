import AppKit
import Combine
import Foundation

/// The File Search tab: a live list of every file, newest first until another
/// order is picked.
///
/// The index belongs to the app and not to the tab, so it goes on following the
/// disk with the window closed. The list itself is only worked out while the
/// tab can be seen.
@MainActor
final class FileSearchModel: ObservableObject {
    static let shared = FileSearchModel()

    static let firstPage = 300, nextPage = 1000, maxRows = 10_000
    /// How often the list may change while files are being written.
    static let liveInterval: TimeInterval = 0.4

    @Published var text = "" { didSet { if text != oldValue { searchSoon() } } }
    @Published var usesRegex = false { didSet { searchNow() } }
    @Published var matchesPath = false { didSet { searchNow() } }
    @Published var matchesCase = false { didSet { searchNow() } }
    @Published var hidesFutureDates: Bool {
        didSet {
            defaults.set(hidesFutureDates, forKey: Self.hidesFutureDatesKey)
            searchNow()
        }
    }
    @Published private(set) var sort = FileSearchSort.modified
    @Published private(set) var descending = true

    @Published private(set) var page = FileSearchPage()
    /// Goes up with each new question, so the table knows to go back to the top.
    @Published private(set) var searchNumber = 0
    @Published private(set) var isReadingDisk = false
    @Published private(set) var access = ScanAccess.limited

    /// Holds the list still while a right-click menu is open for one of its rows.
    var isPaused = false

    private static let hidesFutureDatesKey = "fileSearch.hidesFutureDates"
    private let indexer: FileIndexer
    private let defaults: UserDefaults
    private let readAccess: @Sendable () -> ScanAccess
    private var isStarted = false
    private var limit = firstPage
    private var typing: Task<Void, Never>?
    private var live: Task<Void, Never>?
    private var isSearching = false
    private var needsSearch = false
    private var shownChange = -1
    private var driveObservers: [NSObjectProtocol] = []

    init(
        defaults: UserDefaults = .standard,
        indexer: FileIndexer? = nil,
        access: @escaping @Sendable () -> ScanAccess = { ScanAccess.current() }
    ) {
        self.defaults = defaults
        readAccess = access
        self.indexer = indexer ?? FileIndexer { FileIndexScope.current(access: access()) }
        hidesFutureDates = defaults.object(forKey: Self.hidesFutureDatesKey) as? Bool ?? true
    }

    // MARK: The index

    /// Starts reading the disk. Once started, only a change of access reads it again.
    func start() {
        let now = readAccess()
        guard !isStarted || now != access else { return }
        access = now
        if !isStarted { watchDrives() }
        isStarted = true
        isReadingDisk = true
        indexer.start()
    }

    /// A drive that comes or goes changes what there is to list.
    private func watchDrives() {
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            driveObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.isStarted, self.access == .full else { return }
                    self.isReadingDisk = true
                    self.indexer.start()
                }
            })
        }
    }

    // MARK: The question

    func sortBy(_ column: FileSearchSort, descending: Bool) {
        guard column != sort || descending != self.descending else { return }
        sort = column
        self.descending = descending
        searchNow()
    }

    private func searchSoon() {
        typing?.cancel()
        typing = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 80_000_000)
            guard !Task.isCancelled else { return }
            self?.searchNow()
        }
    }

    private func searchNow() {
        limit = Self.firstPage
        searchNumber += 1
        Task { await search() }
    }

    /// The table is scrolled close to its end.
    func loadMore() {
        guard page.files.count >= limit, limit < Self.maxRows, page.total > limit else { return }
        limit = min(limit + Self.nextPage, Self.maxRows)
        Task { await search() }
    }

    private var query: FileSearchQuery {
        var tomorrow: Int64?
        if hidesFutureDates,
           let day = Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: Date())) {
            tomorrow = Int64(day.timeIntervalSince1970) * 1_000_000_000
        }
        return FileSearchQuery(
            text: text, usesRegex: usesRegex, matchesPath: matchesPath, matchesCase: matchesCase,
            sort: sort, descending: descending, hidesModifiedFrom: tomorrow
        )
    }

    /// One search at a time. A question asked meanwhile is answered next.
    private func search() async {
        needsSearch = true
        guard !isSearching else { return }
        isSearching = true
        defer { isSearching = false }
        while needsSearch {
            needsSearch = false
            let query = query, limit = limit, number = searchNumber, index = indexer.index
            let change = index.changeCount
            let answer = await Task.detached(priority: .userInitiated) { index.search(query, limit: limit) }.value
            guard number == searchNumber else { continue }
            shownChange = change
            if answer != page { page = answer }
        }
    }

    // MARK: Live updates

    /// Follows the disk until the tab goes away.
    func setVisible(_ visible: Bool) {
        live?.cancel()
        live = nil
        guard visible else { return }
        start()
        live = Task { [weak self] in
            while !Task.isCancelled {
                let started = Date()
                await self?.refresh()
                // A slow answer (a regular expression over every file) is asked
                // for less often, so it never keeps the Mac busy.
                let pause = min(max(Date().timeIntervalSince(started) * 8, Self.liveInterval), 15)
                try? await Task.sleep(nanoseconds: UInt64(pause * 1_000_000_000))
            }
        }
    }

    private func refresh() async {
        let reading = indexer.isWalking
        if reading != isReadingDisk { isReadingDisk = reading }
        guard !isPaused, indexer.index.changeCount != shownChange else { return }
        await search()
    }
}
