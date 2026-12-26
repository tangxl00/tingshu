import XCTest
@testable import tingshu

final class ListeningUpgradeTests: XCTestCase {
    func testGridAppliesToBooksAndNotActionsOnBothPlatforms() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
        for (base, books, lists) in [
            ("tingshu/UI/", ["Shelf/ShelfScreen.swift", "Discover/DiscoverScreen.swift", "Hot/HotScreen.swift", "Mine/HistoryScreen.swift"],
             ["Components/SpeedSheet.swift", "Player/ListeningActions.swift", "Mine/MineScreen.swift", "Mine/SourceManageScreen.swift"]),
            ("../../android_app/lib/ios_style/", ["shelf_screen.dart", "discover_screen.dart", "hot_screen.dart", "history_screen.dart"],
             ["chapter_picker.dart", "listening_tools.dart", "mine_screen.dart", "source_manage_screen.dart"])
        ] {
            for file in books + lists {
                let code = try String(contentsOf: root.appendingPathComponent(base + file), encoding: .utf8)
                XCTAssertEqual(code.contains("BookGrid"), books.contains(file), file)
                if lists.contains(file) {
                    XCTAssertFalse(code.contains("GridView"), file)
                    XCTAssertFalse(code.contains("LazyVGrid"), file)
                }
                if file == books[1] {
                    XCTAssertFalse(code.contains("HotScreen("), file)
                }
            }
        }
    }

    func testDiscoverResultsRankAndPreserveDifferentEditions() {
        let one = FavoriteModel(src: "tingyou", albumId: 8, title: "长安", author: "林", teller: "甲").toAlbum()
        let two = FavoriteModel(src: "qingting", albumId: 8, title: "长安", author: "林", teller: "乙").toAlbum()
        let other = FavoriteModel(src: "bili", albumId: 9, title: "长安", author: "江").toAlbum()
        let partial = FavoriteModel(src: "bili", albumId: 10, title: "长安旧事").toAlbum()
        let narrator = FavoriteModel(src: "bili", albumId: 11, title: "夜行", teller: "长安").toAlbum()
        let results = EditionGroup.results([narrator, partial, one, two, one, other], matching: "长安")
        XCTAssertEqual(results.map(\.first.title), ["长安", "长安", "长安旧事", "夜行"])
        XCTAssertEqual(results.first?.books.map(\.listeningKey), ["tingyou:8", "qingting:8"])
        XCTAssertEqual(results[1].books.map(\.listeningKey), ["bili:9"])
        XCTAssertTrue(EditionGroup.results([], matching: "空").isEmpty)
        let initial = EditionGroup.results([partial, narrator], matching: "长安")
        let pinned = Dictionary(uniqueKeysWithValues: initial.enumerated().map { ($0.element.id, $0.offset) })
        let restored = EditionGroup.results([one, narrator, two, partial], matching: "长安", preserving: pinned)
        XCTAssertEqual(restored.map(\.first.title), ["长安旧事", "夜行", "长安"])
        XCTAssertEqual(restored.last?.books.count, 2)
    }

    func testShortSourceNamesForExistingAndNewBooks() {
        XCTAssertEqual(SourceRegistry.displayName(src: "tingyou"), "听友")
        XCTAssertEqual(SourceRegistry.displayName(src: "tingyou_web"), "听友网站")
        for id in ["qingting", "wuyu_qingting", "tingyou_qingting"] {
            XCTAssertEqual(SourceRegistry.displayName(src: id), "蜻蜓")
        }
        for source in DiscoverCatalog.sourceOptions {
            XCTAssertEqual(SourceRegistry.displayName(src: source.id), source.name)
        }
    }

    func testChapterRangesUseOriginalIndicesAndRealLastChapter() {
        for total in [0, 1, 50, 99, 100] {
            XCTAssertFalse(ChapterRanges.enabled(total))
            XCTAssertEqual(ChapterRanges.bounds(total: total, group: 0), 0..<total)
        }
        for total in [101, 150, 151, 167, 2500, 2501] {
            XCTAssertTrue(ChapterRanges.enabled(total))
            let groups = 0..<ChapterRanges.count(total)
            let pages = groups.map { ChapterRanges.bounds(total: total, group: $0) }
            XCTAssertEqual(pages.flatMap { Array($0) }, Array(0..<total))
            for (index, page) in pages.enumerated() {
                XCTAssertTrue((1...50).contains(page.count))
                XCTAssertEqual(ChapterRanges.group(of: page.lowerBound, total: total), index)
                XCTAssertEqual(ChapterRanges.group(of: page.upperBound - 1, total: total), index)
            }
        }
        XCTAssertEqual((0...3).map { ChapterRanges.label(total: 167, group: $0) },
                       ["1-50", "51-100", "101-150", "151-167"])
        XCTAssertEqual(ChapterRanges.label(total: 101, group: 2), "101-101")
    }

    @MainActor func testShelfLaunchRefreshCountsAllButDownloadsAtMostFiveOncePerBook() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let books = (1...6).map { id in
            FavoriteModel(src: "bili", albumId: Int64(id), title: "测试", chapterCount: id == 2 ? nil : 2).toAlbum()
        }
        let list = (0..<10).map { n in
            Chapter(chapterId: Int64(200 + n), index: n, title: "章节", durationSec: nil, isPaid: n == 3)
        }
        let key = books[0].listeningKey
        defaults.set(false, forKey: "auto_updates")
        defaults.set(true, forKey: "wifi_only")
        defaults.set(false, forKey: "cache_updates")
        defaults.set(1, forKey: "new_" + key)
        var loaded: [Int64] = []
        var cached: [Int64: [Int]] = [:]
        var downloadOrder: [Int64] = []
        func run() async {
            await ShelfUpdates.refresh(books: books + [books[0]],
                preferred: books[5].listeningKey, defaults: defaults,
                eligible: { $0.albumId != 3 },
                load: { book in
                    loaded.append(book.albumId)
                    if book.albumId == 4 { throw URLError(.notConnectedToInternet) }
                    if book.albumId == 5 { return [] }
                    return list
                },
                cache: { book, chapter in
                    cached[book.albumId, default: []].append(chapter.index)
                    downloadOrder.append(book.albumId)
                })
        }
        await run()
        XCTAssertEqual(loaded, [6, 1, 2, 4, 5])
        XCTAssertEqual(downloadOrder, [6, 6, 6, 6, 6, 1, 1, 1, 1, 1])
        XCTAssertEqual(cached, [1: [2, 4, 5, 6, 7], 6: [2, 4, 5, 6, 7]])
        XCTAssertEqual(defaults.integer(forKey: "new_" + key), 9)
        XCTAssertEqual(defaults.integer(forKey: "total_" + books[1].listeningKey), 10)
        XCTAssertNil(defaults.object(forKey: "new_" + books[1].listeningKey))
        cached.removeAll()
        await run()
        XCTAssertTrue(cached.isEmpty)
        XCTAssertEqual(defaults.integer(forKey: "new_" + key), 9)
    }

    func testCompactControlsAndChapterBarsOnBothPlatforms() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
        func source(_ file: String) throws -> String {
            try String(contentsOf: root.appendingPathComponent(file), encoding: .utf8)
        }
        let android = "../../android_app/lib/ios_style/"
        let ios = "tingshu/UI/"
        for file in [ios + "Album/AlbumScreen.swift", ios + "Components/SpeedSheet.swift",
                     android + "album_screen.dart", android + "chapter_picker.dart"] {
            let src = try source(file)
            XCTAssertTrue(src.contains("ChapterRangeBar("), file)
            for old in ["输入章号或章节名", "加入播放队列", "查找章节", "每 100 章", ".searchable("] {
                XCTAssertFalse(src.contains(old), file)
            }
        }
        for file in [ios + "Components/MiniPlayerBar.swift", android + "widgets.dart"] {
            let mini = try source(file)
            XCTAssertTrue(mini.contains("mini_play_pause"))
            XCTAssertFalse(mini.contains("nextChapter"))
        }
        let shelf = try source(ios + "Shelf/ShelfScreen.swift")
        XCTAssertFalse(shelf.contains("moreMenu"))
        XCTAssertFalse(shelf.contains(".topBarLeading"))
        XCTAssertTrue(try source(ios + "ContentView.swift").contains("shelfUpdates.startIfNeeded"))
        XCTAssertTrue(try source(android + "app.dart").contains("ShelfUpdates(LocalStore.instance, router).run()"))
        XCTAssertTrue(try source("tingshu/Playback/PlaybackManager.swift").contains("request.allowsCellularAccess = true"))
    }

    private let chapters = [
        Chapter(chapterId: 104, index: 1, title: "序章", durationSec: 100),
        Chapter(chapterId: 105, index: 2, title: "重逢", durationSec: 110),
        Chapter(chapterId: 106, index: 3, title: "重逢", durationSec: 120)
    ]

    func testLookupUsesVisibleNumberAndNeverGuessesFromAStaleIndex() {
        XCTAssertEqual(ListeningLibrary.matches(chapters, query: " 2 "), [1])
        XCTAssertEqual(ListeningLibrary.matches(chapters, query: "重"), [1, 2])
        XCTAssertEqual(ListeningLibrary.matches(chapters, query: "0"), [])
        XCTAssertEqual(ListeningLibrary.verifiedPosition(in: chapters, index: 0, title: "序章"), 0)
        XCTAssertEqual(ListeningLibrary.verifiedPosition(in: chapters, index: 3, title: "重逢"), 2)
        XCTAssertNil(ListeningLibrary.verifiedPosition(in: chapters, index: 1, title: "重逢"))
        XCTAssertNil(ListeningLibrary.verifiedPosition(in: chapters, index: 2, title: "旧章节"))
    }

    @MainActor func testOlderSearchCannotOverwriteNewSourceStatus() {
        let latency = SearchLatency()
        let now = Date()
        latency.record("source", since: now, elapsed: 32, success: true)
        latency.record("source", since: now.addingTimeInterval(-1), elapsed: 5000, success: false)
        XCTAssertEqual(latency.milliseconds["source"], 32)
        latency.record("source", since: now.addingTimeInterval(1), elapsed: 5000, success: false)
        XCTAssertEqual(latency.milliseconds["source"], -1)
    }

    func testRetryIsLimitedToSelectedEnabledSources() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SourceEnabledStore(defaults: defaults)
        let chosen = try XCTUnwrap(store.enabledSearchSources().first)
        let searcher = AggregateSearcher(searcher: Build51FeatureTests.B51FakeSearcher(), enabledStore: store)
        let outcome = await searcher.search(keyword: "测试", limitingTo: [chosen, "missing"])
        XCTAssertEqual(outcome.searchedSources, [chosen])
    }

    func testRewindBoundariesAndPreferences() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        func start(_ seconds: Int64) -> Int64 {
            ListeningLibrary.resume(40000, since: 1000, now: 1000 + seconds * 1000, defaults: defaults)
        }
        XCTAssertEqual([29,30,300,1800,86400].map { start($0) }, [40000,37000,30000,20000,10000])
        defaults.set(5, forKey: "rewind_seconds")
        XCTAssertEqual(start(300), 35000)
        defaults.set(false, forKey: "auto_rewind")
        XCTAssertEqual(start(300), 40000)
    }

    func testMarksAndCompletedIDsSurviveRestartWithoutInferringEarlierChapters() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let library = ListeningLibrary(defaults: defaults)
        let mark = ListeningMark(chapter: 106, title: "重逢", position: 3456)
        library.finish(106, in: "bili:42")
        library.toggle(mark, in: "bili:42")
        let restored = ListeningLibrary(defaults: defaults)
        XCTAssertEqual(restored.completed("bili:42"), [106])
        XCTAssertEqual(restored.bookmarks("bili:42").first?.position, 3456)
        XCTAssertTrue(restored.completed("tingyou:42").isEmpty)
        restored.setFinished([105,106], key: "bili:42", value: false)
        XCTAssertTrue(restored.completed("bili:42").isEmpty)
    }

    func testAndroidBackupLoadsWithNullableCoverAndAdditionalChapterFields() throws {
        let data = Data(#"""
        {"version":1,"favorites":[],"histories":[{"source":"bili","albumId":42,"albumTitle":"书","coverUrl":null,"chapterIdx":0,"chapterId":104,"ordinal":1,"chapterTitle":"序章","positionMs":456,"durationMs":100000,"updatedAt":1000}],"books":[{"key":"bili:42","group":"待听","pinned":true,"rate":1.25,"done":["106"],"marks":[{"chapter":104,"title":"序章","position":456}]}]}
        """#.utf8)
        let decoded = try JSONDecoder().decode(LibraryArchive.self, from: data)
        let again = try JSONDecoder().decode(LibraryArchive.self, from: JSONEncoder().encode(decoded))
        XCTAssertEqual(again.histories.first?.positionMs, 456)
        XCTAssertEqual(again.books.first?.rate, 1.25)
        XCTAssertEqual(again.books.first?.marks.first?.chapter, 104)
        XCTAssertEqual(again.books.first?.done, ["106"])
    }

    func testQuietGapsKeepSpeechMarginsAndRespectShortPauses() {
        var profile = ChapterProfile()
        for ms in [0, 900, 1000, 4000] as [Int64] {
            let voice = ms == 900 || ms == 4000
            profile.append(at: ms, peak: voice ? 0.7 : 0, rms: voice ? 0.2 : 0, trim: true, normalize: true)
        }
        XCTAssertEqual(profile.gain, 0.5, accuracy: 0.001)
        XCTAssertNil(profile.skipTarget(at: 500))
        XCTAssertNil(profile.skipTarget(at: 1100))
        XCTAssertEqual(profile.skipTarget(at: 2000), 3700)
        XCTAssertNil(profile.skipTarget(at: 3800))
    }
}
