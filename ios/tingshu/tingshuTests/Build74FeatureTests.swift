import XCTest
import Observation
@testable import tingshu

/// v2.0.10 · 七项新功能的逻辑守卫：
/// 1. 连续听书天数（纯函数 nextStreak + 持久化）
/// 2. 时间戳书签（模型字段 / 排序）
/// 3. 详情页相关推荐（打分排序、排除自身）
/// 4. 热播榜（按播放量排序）
/// 5. 搜索发现词（双端同清单）
/// 6. 定时淡出（音量线性递减纯函数）
/// 7. 快捷入口（URL 动作解析）
final class Build74FeatureTests: XCTestCase {

    // MARK: - 1 连续听书天数

    func testNextStreakSameDayKeepsCount() {
        XCTAssertEqual(ListeningTimeStore.nextStreak(
            lastDay: "2026-12-04", today: "2026-12-04", current: 5), 5)
    }

    func testNextStreakConsecutiveDayIncrements() {
        XCTAssertEqual(ListeningTimeStore.nextStreak(
            lastDay: "2026-12-03", today: "2026-12-04", current: 5), 6)
    }

    func testNextStreakBrokenDayResetsToOne() {
        XCTAssertEqual(ListeningTimeStore.nextStreak(
            lastDay: "2026-12-01", today: "2026-12-04", current: 9), 1)
    }

    func testPreviousDayKeyCrossesMonth() {
        XCTAssertEqual(ListeningTimeStore.previousDayKey(after: "2026-12-01"), "2026-11-30")
    }

    func testListeningTimeStorePersistsStreak() {
        let suite = "Build74Streak-\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else {
            XCTFail("无法创建隔离 suite"); return
        }
        let store = ListeningTimeStore(defaults: defaults)
        store.addSession(1000)
        XCTAssertEqual(store.streakDays, 1)
        store.addSession(2000)
        XCTAssertEqual(store.streakDays, 1, "同一天不重复累加")
        XCTAssertEqual(store.totalMs, 3000)
    }

    // MARK: - 2 时间戳书签

    func testBookmarkPositionText() {
        let bm = BookmarkModel(src: "tingyou", albumId: 1, albumTitle: "书",
                               chapterIdx: 3, chapterTitle: "第3章", positionMs: 65_000)
        XCTAssertEqual(bm.positionText, "01:05")
        XCTAssertEqual(bm.albumKey, "tingyou_1")
    }

    // MARK: - 3 相关推荐

    private func candidate(_ id: Int64, _ title: String, author: String? = nil,
                           teller: String? = nil, src: String = "tingyou",
                           category: String? = nil) -> RecommendationService.Candidate {
        .init(src: src, albumId: id, title: title, author: author, teller: teller,
              category: category, coverUrl: nil, playCount: nil)
    }

    func testRelatedPrefersSameAuthor() {
        let base = candidate(1, "本书", author: "张三")
        let list = [
            candidate(2, "同作者", author: "张三"),
            candidate(3, "同音源", author: "李四"),
            candidate(4, "同播音", teller: "播音甲"),
        ]
        let related = RecommendationService.related(to: base, from: list)
        XCTAssertEqual(related.first?.title, "同作者")
    }

    func testRelatedExcludesSelf() {
        let base = candidate(1, "本书", author: "张三")
        let related = RecommendationService.related(to: base, from: [base])
        XCTAssertTrue(related.isEmpty)
    }

    // MARK: - 4 热播榜

    func testHotRankSortsByPlayCount() {
        let list = [
            candidate(1, "冷门").withPlayCount(1),
            candidate(2, "热门").withPlayCount(99),
            candidate(3, "中等").withPlayCount(10),
        ]
        let ranked = RecommendationService.hotRank(list, limit: 2)
        XCTAssertEqual(ranked.map(\.title), ["热门", "中等"])
    }

    // MARK: - 5 搜索发现词

    func testDiscoveryKeywordsNonEmpty() {
        XCTAssertFalse(RecommendationService.defaultDiscoveryKeywords.isEmpty)
        XCTAssertTrue(RecommendationService.defaultDiscoveryKeywords.contains("有声小说"))
    }

    // MARK: - 6 定时淡出

    func testFadeVolumeLinear() {
        XCTAssertEqual(PlaybackManager.fadeVolume(elapsed: 0), 1.0)
        XCTAssertEqual(PlaybackManager.fadeVolume(elapsed: 15), 0.5, accuracy: 0.001)
        XCTAssertEqual(PlaybackManager.fadeVolume(elapsed: 30), 0.0, accuracy: 0.001)
    }

    func testFadeVolumeClamps() {
        XCTAssertEqual(PlaybackManager.fadeVolume(elapsed: -5), 1.0)
        XCTAssertEqual(PlaybackManager.fadeVolume(elapsed: 100), 0.0)
    }

    // MARK: - 7 快捷入口

    func testHomeShortcutActionParsing() {
        guard let url = URL(string: "tingshu://resume") else {
            XCTFail("URL 构造失败"); return
        }
        XCTAssertEqual(HomeShortcuts.action(for: url), "resume")
        guard let other = URL(string: "https://example.com") else { return }
        XCTAssertNil(HomeShortcuts.action(for: other))
    }
}

extension RecommendationService.Candidate {
    func withPlayCount(_ count: Int) -> RecommendationService.Candidate {
        .init(src: src, albumId: albumId, title: title, author: author,
              teller: teller, category: category, coverUrl: coverUrl, playCount: count)
    }
}
