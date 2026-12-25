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
