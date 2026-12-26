import XCTest
@testable import tingshu

final class ChapterPrefetchTests: XCTestCase {

    func testPriorityRespectsBothLimitsAndSwitchingBooks() {
        typealias Cache = ChapterAudioCache
        func entry(_ id: Int64, _ index: Int, _ time: Double, _ mb: Int64 = 1,
                   source: String = "tingyou") -> Cache.Entry {
            let key = PlayUri.build(src: source, albumId: id, chapterIdx: index)
            return Cache.Entry(name: Cache.sanitizedFileName(forKey: key),
                               date: Date(timeIntervalSince1970: time), size: mb * 1024 * 1024)
        }
        let current = entry(1, 77, 0, 150)
        let next = entry(1, 81, 1, 150)
        let other = entry(10, 77, 2, 100)
        let diffSource = entry(1, 77, 3, 100, source: "bili")
        let priority = Cache.Priority(source: "tingyou", albumId: 1, chapters: [77, 81])
        XCTAssertEqual(Set(priority.evictions([current, next, other, diffSource])),
                       Set([other.name, diffSource.name]))
        XCTAssertEqual(priority.evictions([current, entry(1, 81, 2, 151)]), [next.name])
        let switched = Cache.Priority(source: "tingyou", albumId: 10, chapters: [77])
        XCTAssertEqual(switched.evictions([current, next, other]), [current.name])
        let recent = entry(1, 999, 0)
        let rest = (1...10).map { entry(10, $0, Double($0)) }
        XCTAssertEqual(priority.evictions([recent] + rest), [rest[0].name])
        XCTAssertEqual(Cache.Priority().evictions([recent] + rest), [recent.name])
    }

    func testPrefetchWindowCoversFiveFollowingChapters() {
        XCTAssertEqual(PlaybackManager.prefetchRange(currentIndex: 0, totalCount: 20), 1..<6)
        XCTAssertEqual(PlaybackManager.prefetchRange(currentIndex: 7, totalCount: 20), 8..<13)
    }

    func testPrefetchWindowStopsAtLastChapter() {
        XCTAssertEqual(PlaybackManager.prefetchRange(currentIndex: 17, totalCount: 20), 18..<20)
        XCTAssertEqual(PlaybackManager.prefetchRange(currentIndex: 18, totalCount: 20), 19..<20)
        XCTAssertNil(PlaybackManager.prefetchRange(currentIndex: 19, totalCount: 20))
    }

    func testCacheFileNameIsStableAndFilesystemSafe() {
        let name = ChapterAudioCache.sanitizedFileName(forKey: "tingyou-chapter://1/2?x=3")
        XCTAssertTrue(name.hasSuffix(".m4a"))
        XCTAssertFalse(name.contains("/"))
        XCTAssertFalse(name.contains(":"))
        XCTAssertFalse(name.contains("?"))
        XCTAssertEqual(name, ChapterAudioCache.sanitizedFileName(forKey: "tingyou-chapter://1/2?x=3"))
    }

    /// 源码形态守卫：播放装载必须优先命中本地缓存，预取必须覆盖后续章节。
    func testPlaybackWiresDiskCacheAndFiveChapterWindow() throws {
        let rel = "tingshu/Playback/PlaybackManager.swift"
        let testDir = (#filePath as NSString).deletingLastPathComponent
        let projectDir = (testDir as NSString).deletingLastPathComponent
        let path = projectDir + "/" + rel
        guard let src = try? String(contentsOfFile: path, encoding: .utf8) else {
            throw NSError(domain: "TestSourceMissing", code: 1)
        }
        XCTAssertTrue(src.contains("ChapterAudioCache.shared.cachedFileURL"),
                      "播放装载未接入本地缓存")
        XCTAssertTrue(src.contains("prefetchAheadCount = 5"),
                      "预取窗口不是 5 章")
        XCTAssertTrue(src.contains("ChapterAudioCache.shared.prefetch"),
                      "预取未下载音频到本地")
    }
}
