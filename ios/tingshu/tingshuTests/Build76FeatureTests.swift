import XCTest
@testable import tingshu

/// v2.0.12 · 热播 Tab 四榜单 + 发现页排版的逻辑守卫。
/// 1. 四榜单枚举顺序与显示名（双端必须一致）
/// 2. section 映射（完本榜复用 hot，其余用自身 rawValue）
/// 3. 完本榜本地过滤（status==0 保留，缺失/连载剔除）
/// 4. 构建号断言（升版本脚本自动维护）
final class Build76FeatureTests: XCTestCase {
    func testBuildNumber() {
        let bundle = Bundle(for: Build76FeatureTests.self)
        let build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        XCTAssertEqual(build, "76", "CFBundleVersion 必须为 76")
    }

    func testRankTabOrderAndTitles() {
        let tabs = RecommendationService.RankTab.allCases
        XCTAssertEqual(tabs.map(\.rawValue), ["hot", "new", "finished", "serial"])
        XCTAssertEqual(tabs.map(\.title), ["热播榜", "上升榜", "完本榜", "追更榜"])
    }

    func testRankTabSectionMapping() {
        XCTAssertEqual(RecommendationService.RankTab.hot.section, "hot")
        XCTAssertEqual(RecommendationService.RankTab.rising.section, "new")
        // 完本榜复用 hot 后本地过滤（实测 hot 前 90 条约 64 本完本）
        XCTAssertEqual(RecommendationService.RankTab.finished.section, "hot")
        XCTAssertEqual(RecommendationService.RankTab.serial.section, "serial")
    }

    func testOnlyFinishedTabFilters() {
        XCTAssertTrue(RecommendationService.RankTab.finished.filtersFinished)
        XCTAssertFalse(RecommendationService.RankTab.hot.filtersFinished)
        XCTAssertFalse(RecommendationService.RankTab.rising.filtersFinished)
        XCTAssertFalse(RecommendationService.RankTab.serial.filtersFinished)
    }

    func testFinishedOnlyFilter() {
        func album(_ id: Int64, _ status: Int?) -> Album {
            Album(albumId: id, title: "书\(id)", author: nil, teller: nil,
                  coverUrl: nil, intro: nil, category: nil, categoryId: nil,
                  type: nil, typeId: nil, status: status, chapterCount: nil,
                  updatedAt: nil, playCount: nil, available: nil,
                  source: "tingyou", detailPath: nil)
        }
        let input = [album(1, 0), album(2, 1), album(3, nil), album(4, 0)]
        let result = RecommendationService.finishedOnly(input)
        XCTAssertEqual(result.map(\.albumId), [1, 4])
    }
}
