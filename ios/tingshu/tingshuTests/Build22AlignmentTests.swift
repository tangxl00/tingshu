import XCTest
import SwiftUI
@testable import tingshu

// MARK: - build 22 · P1 修复：倍速选择写入 Binding（修复前只回调不写 speed）

final class SpeedSheetBindingTests: XCTestCase {

    func testSelectWritesSpeedBindingAndFiresCallback() {
        var current: Float = 1.0
        var callbackValue: Float?
        let sheet = SpeedSheet(
            speed: Binding(get: { current }, set: { current = $0 }),
            onSelect: { callbackValue = $0 })
        sheet.select(2.0)
        // 修复前：speed Binding 的 set 从不被触发（onSelect 被调用但调用点传空闭包）——倍速点了没反应
        XCTAssertEqual(current, 2.0, "select 必须写入 speed Binding")
        XCTAssertEqual(callbackValue, 2.0, "onSelect 回调照常触发（双保险）")
    }

    func testSelectTracksLatestChoice() {
        var current: Float = 1.0
        let sheet = SpeedSheet(
            speed: Binding(get: { current }, set: { current = $0 }),
            onSelect: { _ in })
        sheet.select(1.5)
        sheet.select(0.75)
        XCTAssertEqual(current, 0.75, "连续选择以最后一次为准")
    }
}

// MARK: - build 22 · 对齐安卓：聚合搜索按启用集过滤

/// 假搜索路由：按源返回固定结果 / 抛指定错误，并记录被搜索的源（验证启用集过滤）。
private final class FakeSearcher: SourceSearching, @unchecked Sendable {
    var results: [String: [Album]] = [:]
    var failures: [String: Error] = [:]
    /// build 24：每源延迟（并行化测试用；并行下 searchedSources 完成顺序不定）
    var delayNanos: UInt64 = 0
    private let lock = NSLock()
    private(set) var searchedSources: [String] = []

    func search(src: String, keyword: String) async throws -> [Album] {
        if delayNanos > 0 { try? await Task.sleep(nanoseconds: delayNanos) }
        lock.lock()
        defer { lock.unlock() }
        searchedSources.append(src)
        if let error = failures[src] { throw error }
        return results[src] ?? []
    }

    /// build 35（测试编译修复）：searchedSources 为 private(set)，
    /// 测试方法外部 removeAll() 是 setter 访问被拒（CI test.log build 34）；
    /// 以同一锁保护的复位方法保留「二次搜索前清空」语义。
    func resetSearchLog() {
        lock.lock()
        defer { lock.unlock() }
        searchedSources.removeAll()
    }
}

final class AggregateSearchTests: XCTestCase {

    private var defaults: UserDefaults!
    private var suiteName: String!

    override func setUp() {
        super.setUp()
        suiteName = "agg-search-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        super.tearDown()
    }

    private func makeStore() -> SourceEnabledStore {
        SourceEnabledStore(defaults: defaults)
    }

    private func album(_ id: Int64, _ title: String, src: String) -> Album {
        Album(albumId: id, title: title, author: nil, teller: nil, coverUrl: nil, intro: nil,
              category: nil, categoryId: nil, type: nil, typeId: nil, status: nil,
              chapterCount: nil, updatedAt: nil, playCount: nil, available: true,
              source: src, detailPath: "/\(id)")
    }

    /// 聚合只搜启用源（关一个源少一个源的结果），且顺序 = searchSources 固定序。
    /// v2.2.5：喜马拉雅 + 唔语蜻蜓接入（4→5 源）——关 B站后听友 + 悦听 +
    /// 喜马拉雅 + 蜻蜓参与，B站结果不出现；旧 qingting 不进入搜索聚合。
    func testAggregatesOnlyEnabledSourcesInFixedOrder() async {
        let store = makeStore()
        store.setEnabled(SourceRegistry.BILI, false) // 关B站

        let searcher = FakeSearcher()
        searcher.results = [
            SourceRegistry.TINGYOU: [album(1, "听友书", src: SourceRegistry.TINGYOU)],
            SourceRegistry.BILI: [album(2, "B站书", src: SourceRegistry.BILI)],
            SourceRegistry.YTYSXS: [album(3, "悦听书", src: SourceRegistry.YTYSXS)],
            SourceRegistry.TINGYOU_WEB: [album(6, "听友网站书", src: SourceRegistry.TINGYOU_WEB)],
            SourceRegistry.CHILDREN: [album(7, "儿童书", src: SourceRegistry.CHILDREN)],
            SourceRegistry.TINGYOU_XIMALAYA: [album(8, "喜马拉雅书", src: SourceRegistry.TINGYOU_XIMALAYA)],
            SourceRegistry.TINGYOU_QINGTING: [album(9, "蜻蜓书", src: SourceRegistry.TINGYOU_QINGTING)],
        ]

        let outcome = await AggregateSearcher(searcher: searcher, enabledStore: store)
            .search(keyword: "书")

        let expected: [String] = [SourceRegistry.TINGYOU, SourceRegistry.YTYSXS,
                                  SourceRegistry.TINGYOU_WEB,
                                  SourceRegistry.CHILDREN,
                                  SourceRegistry.TINGYOU_XIMALAYA, SourceRegistry.TINGYOU_QINGTING]
        XCTAssertEqual(Set(searcher.searchedSources), Set(expected),
                       "v2.3.9 六源（唔语源移除 + teller 双源）；关闭的源不参与搜索，参与集合仍 = 启用集")
        XCTAssertEqual(searcher.searchedSources.count, 6, "每个启用源恰好搜索一次")
        XCTAssertEqual(outcome.searchedSources, expected,
                       "outcome.searchedSources 仍为固定序（结果组装以固定序进行）")
        XCTAssertEqual(outcome.albums.map(\.title), ["听友书", "悦听书", "听友网站书", "儿童书", "喜马拉雅书", "蜻蜓书"],
                       "关闭源的结果不出现")
        XCTAssertTrue(outcome.failedSourceNames.isEmpty)
        XCTAssertFalse(outcome.allFailed)
    }

    /// build 24（P2-2 · 性能）：并行化后结果仍按固定序拼接，且最坏耗时 ≈ 最慢单源
    /// 而非逐源求和。各源各延迟 0.2s（3 源串行和 = 0.6s，并行预期 ≈ 0.2s + 调度开销），
    /// 断言总耗时 < 0.55s（给 CI 调度抖动留 2 倍最慢单源余量）。
    /// v2.0.2：悦听重新接入（2→3 源）。
    func testParallelSearchKeepsFixedOrderAndOverlapsInTime() async {
        let store = makeStore() // 默认全启用
        let searcher = FakeSearcher()
        searcher.delayNanos = 200_000_000
        searcher.results = [
            SourceRegistry.TINGYOU: [album(1, "听友书", src: SourceRegistry.TINGYOU)],
            SourceRegistry.BILI: [album(2, "B站书", src: SourceRegistry.BILI)],
            SourceRegistry.YTYSXS: [album(3, "悦听书", src: SourceRegistry.YTYSXS)],
        ]

        let start = Date()
        let outcome = await AggregateSearcher(searcher: searcher, enabledStore: store)
            .search(keyword: "书")
        let elapsed = Date().timeIntervalSince(start)

        XCTAssertEqual(outcome.albums.map(\.title), ["听友书", "B站书", "悦听书"],
                       "并行化后结果仍按 searchSources 固定序拼接")
        XCTAssertEqual(outcome.searchedSources, SourceEnabledStore.searchSources)
        XCTAssertLessThan(elapsed, 0.55,
                          "并行总耗时应 ≈ 最慢单源（0.2s）而非串行求和（0.6s）；实测 \(elapsed)s")
    }

    /// 关一个源后，该源的结果从聚合中消失（启用开关真正控制搜索范围）。
    /// v2.0.2：悦听重新接入（3 源），关 B站后剩听友 + 悦听。
    func testDisablingSourceRemovesItsResults() async {
        let store = makeStore()
        let searcher = FakeSearcher()
        searcher.results = [
            SourceRegistry.TINGYOU: [album(1, "a", src: SourceRegistry.TINGYOU)],
            SourceRegistry.BILI: [album(2, "b", src: SourceRegistry.BILI)],
            SourceRegistry.YTYSXS: [album(3, "c", src: SourceRegistry.YTYSXS)],
        ]

        let before = await AggregateSearcher(searcher: searcher, enabledStore: store).search(keyword: "k")
        XCTAssertEqual(before.albums.count, 3)

        store.setEnabled(SourceRegistry.BILI, false)
        searcher.resetSearchLog()
        let after = await AggregateSearcher(searcher: searcher, enabledStore: store).search(keyword: "k")
        XCTAssertEqual(after.albums.count, 2, "关B站后其结果消失")
        XCTAssertEqual(after.albums.map(\.title), ["a", "c"])
    }

    /// 单源失败不拖垮整体：失败源名如实透出。
    /// build 45：悦听下架，失败源样本改用 BILI（显示名「B站」）。
    func testFailedSourceSurfacedNotFatal() async {
        let store = makeStore()
        let searcher = FakeSearcher()
        searcher.results = [SourceRegistry.TINGYOU: [album(1, "听友书", src: SourceRegistry.TINGYOU)]]
        searcher.failures[SourceRegistry.BILI] = URLError(.badServerResponse)

        let outcome = await AggregateSearcher(searcher: searcher, enabledStore: store)
            .search(keyword: "书")

        XCTAssertEqual(outcome.albums.map(\.title), ["听友书"], "单源失败不影响其余源聚合")
        XCTAssertEqual(outcome.failedSourceNames, ["B站"], "失败源显示名如实透出")
        XCTAssertFalse(outcome.allFailed, "部分成功不算整体失败")
    }

    /// build 38 · 反馈 1：ting59（59听书网）下架——Ting59AntibotException 类型随
    /// Ting59Adapter 整体删除，testTing59AntibotSurfacedWithAnnotation 一并移除。
    /// build 45 · 反馈 3：悦听下架——AntibotException 类型随 YtysxsAdapter 整体删除，
    /// testAntibotKeywordPropagated 一并移除（AggregateSearchOutcome.antibotKeyword
    /// 字段同轮摘除）。
    ///
    /// 全部参与源失败才 allFailed（对齐安卓 anySuccess 语义）。
    /// v2.3.9：七源——关 B站后剩听友 + 悦听 + 听友FM网站 + 儿童 + 喜马拉雅 + 蜻蜓，六者都失败才 allFailed。
    func testAllFailedOnlyWhenEverySourceFailed() async {
        let store = makeStore()
        store.setEnabled(SourceRegistry.BILI, false)   // 关 B站
        let searcher = FakeSearcher()
        searcher.failures[SourceRegistry.TINGYOU] = URLError(.timedOut)
        searcher.failures[SourceRegistry.YTYSXS] = URLError(.timedOut)
        searcher.failures[SourceRegistry.TINGYOU_WEB] = URLError(.timedOut)
        searcher.failures[SourceRegistry.CHILDREN] = URLError(.timedOut)
        searcher.failures[SourceRegistry.TINGYOU_XIMALAYA] = URLError(.timedOut)
        searcher.failures[SourceRegistry.TINGYOU_QINGTING] = URLError(.timedOut)

        let outcome = await AggregateSearcher(searcher: searcher, enabledStore: store)
            .search(keyword: "k")
        XCTAssertTrue(outcome.allFailed, "全部参与的源失败 → allFailed")
        XCTAssertEqual(Set(outcome.failedSourceNames),
                       Set(["听友FM", "悦听", "喜马拉雅", "蜻蜓FM", "听友FM网站", "儿童"]))
    }

    /// searchSources 固定清单：v2.3.9 七源（听友FM / B站 / 悦听 / 听友网站 / 儿童 /
    /// 听友teller喜马拉雅 / 听友teller蜻蜓）；唔语解析源仅存量书架兼容，导入不参与；
    /// 易听书及其它已下架源不得回归。
    func testSearchSourcesFixedOrderExcludesImport() {
        XCTAssertEqual(SourceEnabledStore.searchSources, [
            SourceRegistry.TINGYOU,
            SourceRegistry.BILI,
            SourceRegistry.YTYSXS,
            SourceRegistry.TINGYOU_WEB,
            SourceRegistry.CHILDREN,
            SourceRegistry.TINGYOU_XIMALAYA,
            SourceRegistry.TINGYOU_QINGTING,
        ])
        XCTAssertFalse(SourceEnabledStore.searchSources.contains(SourceRegistry.XIMALAYA),
                       "v2.3.9 唔语喜马拉雅源已从清单移除（常量/适配器保留）")
        XCTAssertFalse(SourceEnabledStore.searchSources.contains(SourceRegistry.WUYU_QINGTING),
                       "v2.3.9 唔语蜻蜓源已从清单移除（常量/适配器保留）")
        XCTAssertFalse(SourceEnabledStore.searchSources.contains(SourceRegistry.QINGTING),
                       "旧蜻蜓链路仅兼容存量书架，不参与搜索聚合")
        XCTAssertFalse(SourceEnabledStore.searchSources.contains("yitingshu"),
                       "易听书已下架（v2.0.1），不得参与搜索聚合")
        XCTAssertFalse(SourceEnabledStore.searchSources.contains(SourceRegistry.IMPORT),
                       "导入不参与搜索聚合")
        XCTAssertFalse(SourceEnabledStore.searchSources.contains("ting15"), "听十五已下架")
        XCTAssertFalse(SourceEnabledStore.searchSources.contains("mekui"), "书音FM 已下架")
        XCTAssertFalse(SourceEnabledStore.searchSources.contains("ting59"), "59听书网已下架")
    }
}

// MARK: - build 22 · 对齐安卓：至少保留一个启用源

final class SourceEnabledStoreGuardTests: XCTestCase {

    private var defaults: UserDefaults!
    private var suiteName: String!
    private var store: SourceEnabledStore!

    override func setUp() {
        super.setUp()
        suiteName = "src-guard-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        store = SourceEnabledStore(defaults: defaults)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        store = nil
        super.tearDown()
    }

    /// 关到只剩一个搜索源后，关闭最后一个被拒绝（状态不变）。
    /// v2.2.5：五源；须关掉 B站、悦听、喜马拉雅与唔语蜻蜓才到「最后一个」边界。
    func testLastEnabledSourceCannotBeDisabled() {
        // 全新 suite：默认全开（v2.3.8 后 7 源）
        XCTAssertTrue(store.setEnabledGuarded(SourceRegistry.BILI, false))
        XCTAssertTrue(store.setEnabledGuarded(SourceRegistry.YTYSXS, false))
        XCTAssertTrue(store.setEnabledGuarded(SourceRegistry.TINGYOU_XIMALAYA, false))
        XCTAssertTrue(store.setEnabledGuarded(SourceRegistry.TINGYOU_QINGTING, false))
        XCTAssertTrue(store.setEnabledGuarded(SourceRegistry.TINGYOU_WEB, false))
        XCTAssertTrue(store.setEnabledGuarded(SourceRegistry.CHILDREN, false))
        XCTAssertEqual(store.enabledSearchSources(), [SourceRegistry.TINGYOU])

        // 关最后一个：拒绝
        XCTAssertFalse(store.setEnabledGuarded(SourceRegistry.TINGYOU, false),
                       "关闭最后一个启用的搜索源必须被拒绝")
        XCTAssertTrue(store.isEnabled(SourceRegistry.TINGYOU), "拒绝后状态不变（仍启用）")
    }

    /// 拒绝后重新打开其他源、再关上一个源：允许（保护只针对「最后一个」）。
    func testClosingPreviousSourceAllowedAfterReEnable() {
        store.setEnabledGuarded(SourceRegistry.BILI, false)
        store.setEnabledGuarded(SourceRegistry.YTYSXS, false)
        store.setEnabledGuarded(SourceRegistry.TINGYOU_XIMALAYA, false)
        store.setEnabledGuarded(SourceRegistry.TINGYOU_QINGTING, false)
        store.setEnabledGuarded(SourceRegistry.TINGYOU_WEB, false)
        store.setEnabledGuarded(SourceRegistry.CHILDREN, false)
        XCTAssertFalse(store.setEnabledGuarded(SourceRegistry.TINGYOU, false)) // 最后一个，拒绝

        XCTAssertTrue(store.setEnabledGuarded(SourceRegistry.BILI, true), "重新启用B站允许")
        XCTAssertTrue(store.setEnabledGuarded(SourceRegistry.TINGYOU, false), "有了其他启用源后，关闭听友允许")
        XCTAssertEqual(store.enabledSearchSources(), [SourceRegistry.BILI])
    }

    /// 导入源不受「至少一个」保护（不参与搜索聚合，可自由开关）。
    func testImportToggleNotGuarded() {
        store.setEnabledGuarded(SourceRegistry.BILI, false)
        store.setEnabledGuarded(SourceRegistry.YTYSXS, false)
        store.setEnabledGuarded(SourceRegistry.TINGYOU_XIMALAYA, false)
        store.setEnabledGuarded(SourceRegistry.TINGYOU_QINGTING, false)
        store.setEnabledGuarded(SourceRegistry.TINGYOU_WEB, false)
        store.setEnabledGuarded(SourceRegistry.CHILDREN, false)
        // 新增儿童源后共 7 源；关掉其余 6 个搜索源后只剩 tingyou，导入仍可自由关闭
        XCTAssertTrue(store.setEnabledGuarded(SourceRegistry.IMPORT, false),
                     "导入不受最后源保护")
        XCTAssertFalse(store.isEnabled(SourceRegistry.IMPORT))
        // 且导入的开关状态不影响 enabledSearchSources
        XCTAssertEqual(store.enabledSearchSources(), [SourceRegistry.TINGYOU])
    }

    /// toggleSource 翻转语义与定向守卫一致。
    func testToggleSourceFlips() {
        XCTAssertTrue(store.isEnabled(SourceRegistry.BILI))
        XCTAssertTrue(store.toggleSource(SourceRegistry.BILI))
        XCTAssertFalse(store.isEnabled(SourceRegistry.BILI))
        XCTAssertTrue(store.toggleSource(SourceRegistry.BILI))
        XCTAssertTrue(store.isEnabled(SourceRegistry.BILI))
    }
}
