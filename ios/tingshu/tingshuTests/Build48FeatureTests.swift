import XCTest
@testable import tingshu

/// build 48 · 四项需求守卫。
///
/// 需求 1 · 历史搜索「聚焦才显示 + 全量换行显示」（核心断言在
///   Build32RegressionTests.testDiscoverHistoryVisibilityFocusDriven 与
///   Build44/45 的历史区守卫，本文件补边界形态）；
/// 需求 2 · 删除发现页「分类：热门推荐」按钮 → 横向分类标签栏常驻
///   （音源切换联动）；
/// 需求 3 · 删除书架页「导入」tab（含「暂无导入书籍」空态页）；
/// 需求 4 · B站取流超时：backup 镜像自动重试 + watchdog 区分
///   「零字节挂起」与「慢速有数据」两种停滞形态。
///
/// 沙箱无 Swift 工具链，运行时行为（AVFoundation 就绪、镜像可达性）由真机
/// 复测与 CI 兜底；此处锁定可静态验证的接线面与纯判定函数。
final class Build48FeatureTests: XCTestCase {

    // MARK: - 需求 2 · 分类标签栏常驻（删除「分类：热门推荐」按钮）

    /// 需求 2 守卫：折叠面板与入口按钮形态必须消失，横向分类标签栏必须常驻，
    /// 且样式沿用原展开态蓝框（选中粗体主色 / 未选中次级色），
    /// 音源切换后标签栏随之刷新（选中项重置 + 分类源取自当前 browseSource）。
    func testDiscoverCategoryBarAlwaysVisible() throws {
        let src = Self.codeOnly(try Self.loadSource("tingshu/UI/Discover/DiscoverScreen.swift"))
        // 折叠面板与入口按钮形态消失
        let library = try XCTUnwrap(src.components(separatedBy: "private var libraryContent: some View").dropFirst().first)
        XCTAssertFalse(library.contains("DisclosureGroup"),
                       "分类折叠面板必须已删除（build 48 需求 2）")
        XCTAssertFalse(src.contains("categoryExpanded"),
                       "categoryExpanded 展开态必须已删除（build 48 需求 2）")
        XCTAssertFalse(src.contains("Text(\"分类："),
                       "「分类：xxx」入口按钮必须已删除（build 48 需求 2）")
        // v2.4.8：二级分类 chip 第二行删除，分类改由一级分段 Menu 下拉承载。
        XCTAssertFalse(src.contains("ForEach(categories) { cat in"),
                       "二级分类 chip 第二行必须删除（v2.4.8）")
        XCTAssertFalse(src.contains("Button(cat.name)"),
                       "旧分类 chip 按钮必须删除（v2.4.8）")
        XCTAssertTrue(src.contains("ForEach(group.categories) { cat in"),
                      "分类须由一级分段 Menu 下拉承载（v2.4.8）")
        XCTAssertTrue(src.contains("Menu {"),
                      "一级分段须为 Menu 下拉（v2.4.8）")
        XCTAssertTrue(src.contains("selectedCategoryId = cat.id"),
                      "点选分类必须切换选中分类并重载（v2.4.8）")
        // 音源切换联动
        XCTAssertTrue(src.contains("private var categories: [DiscoverCategory]"),
                      "分类数据源必须取自当前 browseSource")
        XCTAssertTrue(src.contains("selectedCategoryId = DiscoverCatalog.categories(for: src).first?.id ?? \"\""),
                      "切换音源必须重置选中分类（标签栏随音源刷新）")
    }

    // MARK: - 需求 4 · B站取流超时：镜像自动重试 + 两种停滞形态区分

    /// 需求 4 守卫（接线面）：resolve 阶段一次取回「主选 + backup 镜像链」，
    /// watchdog 超时后自动切镜像重试（上限 3 次），链耗尽才报错；
    /// b47 的 Content-Type 改写 / ftyp 嗅探 / Referer+Range 注入不得回退。
    func testBiliMirrorRetryChainGuard() throws {
        let pm = Self.codeOnly(try Self.loadSource("tingshu/Playback/PlaybackManager.swift"))
        let repo = Self.codeOnly(try Self.loadSource("tingshu/Services/PlaybackRepository.swift"))
        let adapter = Self.codeOnly(try Self.loadSource("tingshu/Services/BiliAdapter.swift"))
        // ① 候选链：主选 + backup 镜像
        XCTAssertTrue(repo.contains("func getPlayUrlCandidates"),
                      "仓储层必须提供候选链接口（主选 + backup 镜像）")
        XCTAssertTrue(pm.contains("getPlayUrlCandidates"),
                      "取流必须走候选链接口（build 48 需求 4）")
        XCTAssertTrue(pm.contains("storeMirrorChain(Array(playUrls.dropFirst()))"),
                      "backup 镜像必须入链备用（build 48 需求 4）")
        XCTAssertTrue(adapter.contains("func audioStreamUrlCandidates"),
                      "适配层必须返回多镜像候选（build 48 需求 4）")
        XCTAssertTrue(adapter.contains("func selectStreamUrlCandidates"),
                      "轨道选择必须返回候选链（build 48 需求 4）")
        XCTAssertTrue(adapter.contains("func deduplicatedUrls"),
                      "候选链必须去重（build 48 需求 4）")
        // ② watchdog 超时切镜像（至少 1 次，上限 3 次）
        XCTAssertTrue(pm.contains("static let mirrorRetryLimit = 3"),
                      "镜像重试上限必须为 3 次（build 48 需求 4）")
        XCTAssertTrue(pm.contains("func takeNextMirrorCandidate"),
                      "必须实现镜像候选出队（build 48 需求 4）")
        XCTAssertTrue(pm.contains("func handleStreamWatchdogFired"),
                      "watchdog 必须走统一处置入口（build 48 需求 4）")
        XCTAssertTrue(pm.contains("自动切换镜像第"),
                      "切镜像必须落到诊断文案（build 48 需求 4）")
        XCTAssertTrue(pm.contains("keepMirrorChain"),
                      "切镜像后重建条目必须保留镜像链（build 48 需求 4）")
        // build 58 · 锚点升位：镜像重写调用新增 resolvedAtMs 参数（镜像与主选
        // 同批解析、同批过期——重写沿用同批时刻，不为过期镜像伪造新鲜度）。
        XCTAssertTrue(pm.contains("storeResolved(key: uri, url: next,"),
                      "切镜像必须重定向占位 URI 缓存（build 48 需求 4）")
        // ③ 两种停滞形态区分 + 诊断文案标注
        XCTAssertTrue(pm.contains("static let streamProgressFloorBytes: Int64 = 16 * 1024"),
                      "渐进判定阈值必须为 16KB（build 48 需求 4）")
        XCTAssertTrue(pm.contains("case progressing"),
                      "必须有「数据在缓慢到达」判定分支（build 48 需求 4）")
        XCTAssertTrue(pm.contains("case stalledNoData"),
                      "必须有「零字节挂起」判定分支（build 48 需求 4）")
        XCTAssertTrue(pm.contains("case stalledAfterData"),
                      "必须有「中途停滞」判定分支（build 48 需求 4）")
        XCTAssertTrue(pm.contains("零字节到达"),
                      "诊断文案必须标注零字节形态（build 48 需求 4）")
        XCTAssertTrue(pm.contains("数据中途停滞"),
                      "诊断文案必须标注中途停滞形态（build 48 需求 4）")
        XCTAssertTrue(pm.contains("数据缓慢到达"),
                      "诊断文案必须标注慢速到达形态（build 48 需求 4）")
        XCTAssertTrue(pm.contains("var totalForwardedBytes: Int64"),
                      "代理层必须累计净转发字节（偏移对齐丢弃后）")
        XCTAssertTrue(pm.contains("func resetForwardedBytes"),
                      "换条目必须重置字节计数（build 48 需求 4）")
        // ④ b47 不得回退：Content-Type 改写 / ftyp 嗅探 / Referer+Range 注入
        XCTAssertTrue(pm.contains("static func rewrittenBiliContentType"),
                      "b47 Content-Type 改写不得回退")
        XCTAssertTrue(pm.contains("static func sniffedBiliMp4Mime"),
                      "b47 ftyp 嗅探不得回退")
        XCTAssertTrue(pm.contains("static func applyBiliCdnHeaders"),
                      "b47 Referer/Range 注入不得回退")
    }

    /// 需求 4 守卫（纯判定函数）：watchdog 到点时按「本观察窗净转发字节增量」
    /// 二分——增量 ≥ 16KB 判 progressing（延长观察，不切镜像）；否则零字节判
    /// stalledNoData（真挂起，切镜像），有历史字节判 stalledAfterData
    /// （中途停滞，切镜像）。
    func testStreamStallVerdictDistinguishesTwoStallShapes() {
        // ① 数据在缓慢到达：增量达到阈值 → 延长观察
        XCTAssertEqual(PlaybackManager.streamStallVerdict(previousBytes: 0, currentBytes: 16 * 1024),
                       .progressing(deltaBytes: 16 * 1024))
        // ② 20s 内零字节到达 → 真挂起，切镜像
        XCTAssertEqual(PlaybackManager.streamStallVerdict(previousBytes: 0, currentBytes: 0),
                       .stalledNoData)
        // ③ 曾有数据、中途停滞 → 与挂起等价处理（切镜像），仅文案区分
        XCTAssertEqual(PlaybackManager.streamStallVerdict(previousBytes: 4096, currentBytes: 4096),
                       .stalledAfterData(forwardedBytes: 4096))
        // 边界：16383 < 16384 → 不算渐进（按停滞处理）
        XCTAssertEqual(PlaybackManager.streamStallVerdict(previousBytes: 0, currentBytes: 16 * 1024 - 1),
                       .stalledAfterData(forwardedBytes: 16 * 1024 - 1))
        // 二次观察窗：基线推进后按新基线重新判定（延长观察链路）
        XCTAssertEqual(PlaybackManager.streamStallVerdict(previousBytes: 32 * 1024,
                                                          currentBytes: 32 * 1024 + 16 * 1024),
                       .progressing(deltaBytes: 16 * 1024))
        // 零字节且基线为 0 → 仍是零字节形态（不得误判为中途停滞）
        XCTAssertEqual(PlaybackManager.streamStallVerdict(previousBytes: 0, currentBytes: 0),
                       .stalledNoData)
    }

    // MARK: - 需求 3 · 书架导入 tab 删除（边界口径）

    /// 2.7.1：书架直达收藏，历史独立进入，旧导入数据保留。
    func testShelfHasOnlyFavoritesAndHistoryMovedToMine() throws {
        let src = Self.codeOnly(try Self.loadSource("tingshu/UI/Shelf/ShelfScreen.swift"))
        XCTAssertFalse(src.contains("importedContent"), "导入 tab 内容卡片必须已删除")
        XCTAssertFalse(src.contains("暂无导入书籍"), "导入空态页必须已删除")
        XCTAssertFalse(src.contains("ImportedBookRow"), "导入行视图必须已删除")
        XCTAssertFalse(src.contains("ImportedBookGridItem"), "导入网格项视图必须已删除")
        XCTAssertFalse(src.contains("selectedTab == 2"), "不得残留第三 tab 分支")
        XCTAssertTrue(src.contains("favoritesContent"))
        for removed in ["historyContent", "importMenu", "showDocumentPicker", "showOnlineImport", "showNetDiskInfo", "systemImage: \"plus\""] {
            XCTAssertFalse(src.contains(removed), removed)
        }
        let mine = Self.codeOnly(try Self.loadSource("tingshu/UI/Mine/MineScreen.swift"))
        let settings = try XCTUnwrap(mine.range(of: "Text(\"播放器设置\")"))
        let history = try XCTUnwrap(mine.range(of: "NavigationLink(\"历史\")"))
        let startup = try XCTUnwrap(mine.range(of: "Picker(\"启动页面\""))
        XCTAssertLessThan(settings.lowerBound, history.lowerBound)
        XCTAssertLessThan(history.lowerBound, startup.lowerBound)
        XCTAssertTrue(mine.contains("HistoryScreen()"))
    }

    // MARK: - 工具

    /// 读工程源码（相对工程根的路径），口径与 Build29RegressionTests 一致。
    private static func loadSource(_ rel: String) throws -> String {
        let testDir = (#filePath as NSString).deletingLastPathComponent
        let projectDir = (testDir as NSString).deletingLastPathComponent
        let path = projectDir + "/" + rel
        guard FileManager.default.fileExists(atPath: path) else {
            XCTFail("\(rel) 不存在：\(path)——路径布局变化时请同步修正本测试")
            throw NSError(domain: "TestSourceMissing", code: 1)
        }
        guard let src = try? String(contentsOfFile: path, encoding: .utf8) else {
            XCTFail("\(rel) 不可读：\(path)")
            throw NSError(domain: "TestSourceUnreadable", code: 2)
        }
        return src
    }

    /// 剔除整行注释（trim 后以 // 开头）——删除说明注释里含被断言的标识符名，
    /// 参与判定前必须剔除。
    private static func codeOnly(_ src: String) -> String {
        src.split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.hasPrefix("//") }
            .joined(separator: "\n")
    }
}
