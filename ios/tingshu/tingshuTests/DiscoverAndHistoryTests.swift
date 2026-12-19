import XCTest
@testable import tingshu

/// build 21 · 反馈 7（增强 4）：搜索历史记忆。
/// 判别力：build 20 无 SearchHistoryStore——旧实现下组件不存在、测试无法通过。
final class SearchHistoryStoreTests: XCTestCase {

    private var defaults: UserDefaults!
    private var store: SearchHistoryStore!

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: "search_history_tests_\(UUID().uuidString)")
        store = SearchHistoryStore(defaults: defaults, key: "search_history")
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: defaults.dictionaryRepresentation().keys.first ?? "")
        defaults = nil
        store = nil
        super.tearDown()
    }

    func testAddNewKeywordGoesFirst() {
        store.add("斗罗大陆")
        store.add("遮天")
        XCTAssertEqual(store.all, ["遮天", "斗罗大陆"], "新词置顶")
    }

    func testAddDuplicateMovesToFront() {
        store.add("斗罗大陆")
        store.add("遮天")
        store.add("斗罗大陆")
        XCTAssertEqual(store.all, ["斗罗大陆", "遮天"], "重复词移到队首而非重复入列")
    }

    func testLimitTwenty() {
        for i in 1...25 {
            store.add("词\(i)")
        }
        XCTAssertEqual(store.all.count, SearchHistoryStore.limit, "上限 20 条")
        XCTAssertEqual(store.all.first, "词25", "最新在前")
        XCTAssertEqual(store.all.last, "词6", "最旧的 5 条被淘汰")
    }

    func testBlankKeywordNotRecorded() {
        store.add("   ")
        store.add("")
        XCTAssertTrue(store.all.isEmpty, "空白词不记录")
    }

    func testRemoveSingle() {
        store.add("A")
        store.add("B")
        store.remove("A")
        XCTAssertEqual(store.all, ["B"])
    }

    func testClear() {
        store.add("A")
        store.add("B")
        store.clear()
        XCTAssertTrue(store.all.isEmpty)
    }
}

/// build 21 · 反馈 4/6（增强 2/3）：发现页原始分类目录与分类页 URL 构造。
/// 判别力：build 20 发现页固定 6 个 section 硬编码——DiscoverCatalog 不存在。
final class DiscoverCatalogTests: XCTestCase {

    /// build 37 · 反馈 1：ting15 下架（SourceRegistry.ting15 删除）——以本地构造的
    /// 同形态 config（原黄金值）继续守护 MsrcHtml 分类页解析（同 build 36 ting08 样板）。
    private func ting15Cfg() -> SourceRegistry.MsrcSourceConfig {
        SourceRegistry.MsrcSourceConfig(
            id: "ting15", name: "听十五",
            siteBase: "https://m.ting15.com", referer: "https://m.ting15.com/",
            searchPOST: false, extraLHeader: false,
            searchStart: "class=\"clist\"", searchEnd: "class=\"cpage\"",
            fetchHosts: ["m.ting15.com"],
            imgHosts: ["img-book-oss.guoguo.org.cn", "img-south-oss.guoguo.org.cn"],
            audioExact: ["oss-links.guoguo.org.cn", "cloud.guoguo.org.cn"],
            audioSuffixes: [".guoguo.org.cn"]
        )
    }

    /// v2.4.7 · 三段式：旧 story=评书 假分类删除（上游 rank story 实测返回有声小说，
    /// 与 new 完全相同）；评书改走 category=1 真分类。
    func testTingyouCategoriesUseThreeGroups() {
        let cats = DiscoverCatalog.categories(for: SourceRegistry.TINGYOU)
        XCTAssertFalse(cats.contains { $0.id == "story" }, "story 假评书分类必须删除")
        XCTAssertTrue(cats.contains { $0.id == "c1" }, "评书需走 category=1")
        XCTAssertTrue(cats.contains { $0.id == "c2" }, "小说需走 category=2")
        let groups = DiscoverCatalog.groups(for: SourceRegistry.TINGYOU)
        XCTAssertEqual(groups.map(\.name), ["榜单", "评书", "小说"])
        XCTAssertEqual(groups.flatMap { $0.categories }.map(\.id), cats.map(\.id))
    }

    /// build 37 · 反馈 1：听十五（ting15）/ 书音FM（mekui）下架——分类清单不得残留。
    func testTing15AndMekuiRemovedFromCatalog() {
        XCTAssertTrue(DiscoverCatalog.categories(for: "ting15").isEmpty,
                      "听十五已下架，不再提供分类数据")
        XCTAssertTrue(DiscoverCatalog.categories(for: "mekui").isEmpty,
                      "书音FM 已下架，不再提供分类数据")
        XCTAssertFalse(DiscoverCatalog.sourceOptions.contains { $0.id == "ting15" },
                       "听十五不得残留在发现页可选音源中")
        XCTAssertFalse(DiscoverCatalog.sourceOptions.contains { $0.id == "mekui" },
                       "书音FM 不得残留在发现页可选音源中")
    }

    /// build 36 · 反馈 4：听吧（ting08）已下架——分类清单与可选音源均不得残留。
    func testTing08RemovedFromCatalog() {
        XCTAssertTrue(DiscoverCatalog.categories(for: "ting08").isEmpty,
                      "已下架源不再提供分类数据")
        XCTAssertFalse(DiscoverCatalog.sourceOptions.contains { $0.id == "ting08" },
                       "已下架源不得残留在发现页可选音源中")
    }

    func testUnsupportedSources() {
        // build 45 · 反馈 3：悦听下架——unsupportedSources 集合已清空（空集守卫）
        XCTAssertTrue(DiscoverCatalog.unsupportedSources.isEmpty, "下架源随全链摘除退出 unsupported 集合，集合应为空")
    }

    func testCategoryPageURLBuiltCorrectly() {
        // build 37：ting15 已下架，以本地同形态 config 继续守护 URL 构造逻辑
        let url = DiscoverCatalog.categoryPageURL(cfg: ting15Cfg(), categoryId: "pingshu", page: 2)
        XCTAssertEqual(url, "https://m.ting15.com/pingshu/index2.html")
    }

    func testCategoryPageURLRejectsInvalidCategoryId() {
        // 防 URL 注入：大写/特殊字符/路径穿越的分类 id 拒绝
        XCTAssertNil(DiscoverCatalog.categoryPageURL(cfg: ting15Cfg(), categoryId: "Pingshu", page: 1))
        XCTAssertNil(DiscoverCatalog.categoryPageURL(cfg: ting15Cfg(), categoryId: "../etc", page: 1))
        XCTAssertNil(DiscoverCatalog.categoryPageURL(cfg: ting15Cfg(), categoryId: "a b", page: 1))
    }

    func testCategoryPageURLNilForNonTing15Config() {
        // build 37：mekui 已下架；用本地构造的非 ting15 config 守护「只对 ting15 形态放行」
        let mekuiLike = SourceRegistry.MsrcSourceConfig(
            id: "mekui", name: "书音FM",
            siteBase: "https://m.mekui.com", referer: "https://m.mekui.com/",
            searchPOST: false, extraLHeader: false,
            searchStart: "", searchEnd: "",
            fetchHosts: ["m.mekui.com"], imgHosts: [], audioExact: [], audioSuffixes: [])
        XCTAssertNil(DiscoverCatalog.categoryPageURL(cfg: mekuiLike, categoryId: "any", page: 1),
                     "非 ting15 形态 config 不放行分类页 URL")
    }
}

/// build 21 · 反馈 4/6：分类页 HTML 解析（真实站点黄金样本节选）。
/// ting15 分类页与搜索页同模板（clist 切片 + 相同条目形态；ting08 模板形态样本保留于 MsrcHtmlTests），
/// parseSearch 应直接命中；分页链接 index{N}.html 供 hasMore 判定。
final class DiscoverCategoryParseTests: XCTestCase {

    /// build 37 · 反馈 1：ting15 下架（SourceRegistry.ting15 删除）——以本地构造的
    /// 同形态 config（原黄金值）继续守护 MsrcHtml 分类页解析（同 build 36 ting08 样板）。
    private func ting15Cfg() -> SourceRegistry.MsrcSourceConfig {
        SourceRegistry.MsrcSourceConfig(
            id: "ting15", name: "听十五",
            siteBase: "https://m.ting15.com", referer: "https://m.ting15.com/",
            searchPOST: false, extraLHeader: false,
            searchStart: "class=\"clist\"", searchEnd: "class=\"cpage\"",
            fetchHosts: ["m.ting15.com"],
            imgHosts: ["img-book-oss.guoguo.org.cn", "img-south-oss.guoguo.org.cn"],
            audioExact: ["oss-links.guoguo.org.cn", "cloud.guoguo.org.cn"],
            audioSuffixes: [".guoguo.org.cn"]
        )
    }

    /// m.ting15.com/jingdianpingshu/ 实测结构节选（2026-10-20，条目为真实数据）
    private let ting15CategoryHtml = """
    <html><body>
    <section class="category">
     <h1>经典评书</h1>
     <div class="cate-nav">
      <a href="/jingdianpingshu/index1-order-hits.html" data="order-hits">按人气排</a>
     </div>
     <div class="clist">
       <a href="/jingdianpingshu/2111.html">
      <dl>
       <dt>
        <img src="https://img-book-oss.guoguo.org.cn/Upload/ting/2023/656adaf3c89d8.jpg" alt="李元霸别传" width="78" height="100" />
       </dt>
       <dd>
        <h3>李元霸别传</h3>
           <p>类别：经典评书</p>
          <p>作者：田连元</p>
          <p>播音：田连元</p>
       </dd>
      </dl></a>
     </div>
     <div class="cpage"><a href="/jingdianpingshu/index2.html">下一页</a></div>
    </body></html>
    """

    /// www.ting08.com/pingshu/ 实测结构节选（2026-10-20，条目为真实数据）
    private let ting08CategoryHtml = """
    <html><body>
    <div class="category-list">
       <ul>
       <li>
         <div class="img">
          <a href="/pingshu/2051.html" title="敌后武工队(36回)"><img width="120" height="160" src="https://img-south-oss.guoguo.org.cn/Uploads/ting/CMCoOSEDWcaEAAJ6rABcVjHN.jpg" alt="敌后武工队(36回)" /></a>
         </div>
         <div class="info">
          <h4><a href="/pingshu/2051.html" title="敌后武工队(36回)">敌后武工队(36回)</a></h4>
          <p>类别：评书</p>
          <p>作者：袁阔成</p>
          <p>播音：袁阔成</p>
          <p>状态：全集完结</p>
         </div>
       </li>
       </ul>
      <a href="/pingshu/index2.html" class="next pagegbk" data="p-2">下一页</a>
    </div>
    <aside>侧栏</aside>
    </body></html>
    """

    /// build 37 · 反馈 1：ting15 已下架——本地同形态 config 继续守护解析能力。
    func testParseTing15CategoryPage() {
        let items = MsrcHtml.parseSearch(cfg: ting15Cfg(), html: ting15CategoryHtml)
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items[0].title, "李元霸别传")
        XCTAssertEqual(items[0].detailPath, "/jingdianpingshu/2111.html")
        XCTAssertEqual(items[0].bookId, "2111")
        XCTAssertEqual(items[0].author, "田连元")
        XCTAssertEqual(items[0].teller, "田连元")
        // hasMore 判定：分页区存在下一页链接
        XCTAssertTrue(ting15CategoryHtml.contains("href=\"/jingdianpingshu/index2.html\""))
    }

    /// build 36 · 反馈 4：ting08 源已下架（SourceRegistry.ting08 删除），该真实站点
    /// 样本以本地构造的同形态 config 继续守护 MsrcHtml 的解析与分页判定能力。
    func testParseTing08CategoryPage() {
        let ting08Cfg = SourceRegistry.MsrcSourceConfig(
            id: "ting08", name: "听吧",
            siteBase: "https://www.ting08.com", referer: "https://www.ting08.com/",
            searchPOST: true, extraLHeader: true,
            searchStart: "class=\"category-list\"", searchEnd: "<aside",
            fetchHosts: ["www.ting08.com"],
            imgHosts: ["img-book-oss.guoguo.org.cn"],
            audioExact: ["oss-links.guoguo.org.cn"],
            audioSuffixes: [".guoguo.org.cn"])
        let items = MsrcHtml.parseSearch(cfg: ting08Cfg, html: ting08CategoryHtml)
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items[0].title, "敌后武工队(36回)")
        XCTAssertEqual(items[0].detailPath, "/pingshu/2051.html")
        XCTAssertEqual(items[0].bookId, "2051")
        XCTAssertEqual(items[0].author, "袁阔成")
        XCTAssertEqual(items[0].teller, "袁阔成")
        XCTAssertTrue(ting08CategoryHtml.contains("href=\"/pingshu/index2.html\""))
    }

    func testHasMoreDetectionPattern() {
        // MsrcAdapter.category 的 hasMore 探测规则：精确匹配下一页链接
        let html = "<a href=\"/pingshu/index3.html\">3</a>&nbsp;<a href=\"/pingshu/index2.html\" class=\"next\">下一页</a>"
        XCTAssertTrue(html.contains("href=\"/pingshu/index2.html\""), "第 1 页应探测到 index2 存在")
        XCTAssertFalse(html.contains("href=\"/pingshu/index5.html\""), "不存在的页不应误判")
    }
}

/// build 21 · 反馈 4：发现页 ViewModel 多源加载。
/// 判别力：build 20 loadRank 只支持 tingyou section——不支持源抛错时 UI 只能静默空列表。
final class DiscoverMultiSourceTests: XCTestCase {

    /// 假数据源：rank 与 discoverCategory 可独立控制
    private final class FakeLoader: DiscoverDataLoading, @unchecked Sendable {
        var rankResult: Result<PagedResult<Album>, Error> = .success(PagedResult(items: [], hasMore: false))
        var categoryResult: Result<(albums: [Album], hasMore: Bool), Error> = .success(([], false))
        private(set) var categoryCalls: [(src: String, categoryId: String, page: Int)] = []

        func loadRank(section: String, page: Int) async throws -> PagedResult<Album> {
            try rankResult.get()
        }

        func discoverCategory(src: String, categoryId: String, page: Int) async throws -> (albums: [Album], hasMore: Bool) {
            categoryCalls.append((src, categoryId, page))
            return try categoryResult.get()
        }
    }

    private func makeAlbum(_ id: Int64, _ title: String, src: String) -> Album {
        Album(albumId: id, title: title, author: nil, teller: nil, coverUrl: nil, intro: nil,
              category: nil, categoryId: nil, type: nil, typeId: nil, status: nil,
              chapterCount: nil, updatedAt: nil, playCount: nil, available: true,
              source: src, detailPath: "/\(id)")
    }

    func testLoadCategoryRoutesThroughDiscoverCategory() async {
        let vm = DiscoverViewModel()
        let loader = FakeLoader()
        loader.categoryResult = .success(([makeAlbum(1, "评书一", src: "ting15")], true))
        vm.attach(loader: loader, cache: nil)

        await vm.load(target: .category(src: "ting15", categoryId: "jingdianpingshu"))

        XCTAssertEqual(vm.albums.count, 1)
        XCTAssertEqual(vm.albums.first?.title, "评书一")
        XCTAssertTrue(vm.hasMore)
        XCTAssertEqual(loader.categoryCalls.first?.categoryId, "jingdianpingshu")
        XCTAssertNil(vm.loadError)
    }

    func testUnsupportedSourceSetsLoadError() async {
        let vm = DiscoverViewModel()
        let loader = FakeLoader()
        loader.categoryResult = .failure(URLError(.unsupportedURL))
        vm.attach(loader: loader, cache: nil)

        await vm.load(target: .category(src: "mekui", categoryId: "any"))

        XCTAssertEqual(vm.loadError, "该源暂不支持发现页", "不支持的源如实标注，不静默空列表")
        XCTAssertTrue(vm.albums.isEmpty)
    }

    func testLoadMoreAppendsPagesForCategory() async {
        let vm = DiscoverViewModel()
        let loader = FakeLoader()
        loader.categoryResult = .success(([makeAlbum(1, "页1", src: "ting15")], true))
        vm.attach(loader: loader, cache: nil)

        await vm.load(target: .category(src: "ting15", categoryId: "pingshu"))
        XCTAssertEqual(loader.categoryCalls.first?.page, 1)

        loader.categoryResult = .success(([makeAlbum(2, "页2", src: "ting15")], false))
        await vm.loadMore()
        XCTAssertEqual(loader.categoryCalls.last?.page, 2, "翻页请求第 2 页")
        XCTAssertEqual(vm.albums.map(\.title), ["页1", "页2"])
        XCTAssertFalse(vm.hasMore)
    }

    func testLoadMoreFailsRollsBackPage() async {
        let vm = DiscoverViewModel()
        let loader = FakeLoader()
        loader.categoryResult = .success(([makeAlbum(1, "页1", src: "ting15")], true))
        vm.attach(loader: loader, cache: nil)
        await vm.load(target: .category(src: "ting15", categoryId: "yinyue"))

        loader.categoryResult = .failure(URLError(.timedOut))
        await vm.loadMore() // 第 2 页失败

        loader.categoryResult = .success(([makeAlbum(2, "页2", src: "ting15")], false))
        await vm.loadMore() // 重试应回到第 2 页而不是跳到第 3 页
        XCTAssertEqual(loader.categoryCalls.last?.page, 2, "失败后页码回退，重试不丢页")
    }

    func testRankTargetStillWorks() async {
        let vm = DiscoverViewModel()
        let loader = FakeLoader()
        loader.rankResult = .success(PagedResult(items: [makeAlbum(9, "榜单", src: "tingyou")], hasMore: false))
        vm.attach(loader: loader, cache: nil)

        await vm.load(target: .tingyouRank(section: "recommend"))
        XCTAssertEqual(vm.albums.first?.title, "榜单")
    }
}


/// build 21 · 反馈 3（增强 1）：打开 App 自动记忆上次播放——不出声契约。
/// prepareQueue（区别于 playQueue）只装载队列不调 play()：恢复场景用户点播放才出声。
final class StartupRestoreTests: XCTestCase {

    func testPrepareQueueDoesNotAutoplay() {
        let pm = PlaybackManager(playbackRepository: nil)
        let album = Album(albumId: 1, title: "恢复的书", author: nil, teller: nil,
                          coverUrl: nil, intro: nil, category: nil, categoryId: nil,
                          type: nil, typeId: nil, status: nil, chapterCount: nil,
                          updatedAt: nil, playCount: nil, available: true,
                          source: "tingyou", detailPath: nil)
        let chapters = (1...3).map {
            Chapter(chapterId: Int64($0), index: $0, title: "第\($0)章", durationSec: nil)
        }
        pm.prepareQueue(album: album, chapters: chapters, startIdx: 1, startPosMs: 120_000)
        XCTAssertEqual(pm.currentAlbumTitle, "恢复的书", "专辑应载入播放器（迷你条可见）")
        // prepareQueue 兼容重载：按「章 index 值」匹配（$0.index == startIdx）。
        // 本章 index 为 1/2/3、startIdx=1 → 命中第 1 章（数组位置 0）。
        // build 54 起恢复链路改走 `.arrayPosition`，本用例锁定兼容重载仍按章号值解释。
        XCTAssertEqual(pm.currentChapterIdx, 0, "startIdx=1（1 基连续章节）按章 index 匹配定位到第 1 章（位置 0）")
        XCTAssertFalse(pm.isPlaying, "启动恢复不得自动出声——用户点播放才播")
    }

    /// build 36 返修（CI #2）：startIdx 双语义显式锁定（各自独立用例，防未来回归）。
    /// 语义 A：AlbumScreen 点章传「章 index 值」（ch.index）——按 index 匹配定位。
    func testPrepareQueueIndexValueSemanticsMatchesByIndex() {
        let album = Album(albumId: 2, title: "双语义书", author: nil, teller: nil,
                          coverUrl: nil, intro: nil, category: nil, categoryId: nil,
                          type: nil, typeId: nil, status: nil, chapterCount: nil,
                          updatedAt: nil, playCount: nil, available: true,
                          source: "tingyou", detailPath: nil)
        // 非 0 基乱序 index：5, 9, 13——两种语义在此输入下可区分
        let chapters = [5, 9, 13].map {
            Chapter(chapterId: Int64($0), index: $0, title: "第\($0)章", durationSec: nil)
        }
        let pm = PlaybackManager(playbackRepository: nil)
        // 传「章 index 值」9 → 命中 index==9 的第 2 章（数组位置 1）
        pm.prepareQueue(album: album, chapters: chapters, startIdx: 9)
        XCTAssertEqual(pm.currentChapterIdx, 1, "startIdx=章 index 值时按 index 匹配定位")
    }

    /// 语义 B：`startIdx:` 兼容重载（默认按「章 index 值」解释）在 index 失配时夹取兜底。
    /// build 54 起启动恢复 / 书架恢复 / 打开书定位**不再走 `startIdx:`**，改传
    /// `start:` 的 `.arrayPosition` / `startArrayPosition:`（见 Build54FeatureTests
    /// `testPlaybackManagerArrayPositionAvoidsOffByOneOnOneBasedSource`）；
    /// 本用例保留为兼容重载的边界守卫（越界夹取 / index 无匹配）。
    func testPrepareQueueArrayPositionSemanticsClampsOnIndexMismatch() {
        let album = Album(albumId: 2, title: "双语义书", author: nil, teller: nil,
                          coverUrl: nil, intro: nil, category: nil, categoryId: nil,
                          type: nil, typeId: nil, status: nil, chapterCount: nil,
                          updatedAt: nil, playCount: nil, available: true,
                          source: "tingyou", detailPath: nil)
        let chapters = [5, 9, 13].map {
            Chapter(chapterId: Int64($0), index: $0, title: "第\($0)章", durationSec: nil)
        }
        let pm = PlaybackManager(playbackRepository: nil)
        // 传「数组位置」0（无任何章 index==0）→ index 失配夹取兜底到位置 0
        pm.prepareQueue(album: album, chapters: chapters, startIdx: 0)
        XCTAssertEqual(pm.currentChapterIdx, 0, "startIdx=0 且无章 index==0 → 夹取兜底到 0")
        // 位置越界夹取到末章
        pm.prepareQueue(album: album, chapters: chapters, startIdx: 99)
        XCTAssertEqual(pm.currentChapterIdx, 2, "startIdx 越界时夹取到最后一章")
    }
}
