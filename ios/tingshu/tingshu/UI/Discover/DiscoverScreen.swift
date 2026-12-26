import SwiftUI
import UIKit
import SwiftData

/// 发现页（build 22 · 对齐安卓 v1.3.3；v1.4.1 音源整合改造）：
/// 浏览区支持音源选择（听友FM 主源 + B站 + 59听书网，后两者受「我的→音源管理」开关控制），
/// 选中音源后分类 chips 与书籍列表切换为该源数据；点书经 NavigationLink 直达
/// AlbumScreen（章节即载、点章即播），无任何导入/预览中间页。
/// 「哪些源参与搜索」仍由「我的→音源管理」开关控制（AggregateSearcher）。
/// build 48 · 需求 2：分类折叠面板已删——横向分类标签栏常驻（音源切换联动）。
/// build 48 · 需求 1：历史搜索区改为「聚焦才显示 + 全量换行显示」——截断
/// 分支（≤8 条自然高度 / >8 条 ScrollView 160pt）删除，聚焦判定隔离在叶子视图。
/// 搜索框：聚合全部启用音源（AggregateSearcher，与搜索页同一套逻辑）。
struct DiscoverScreen: View {
    @Environment(\.appContainer) private var appContainer
    @State private var viewModel = DiscoverViewModel()
    /// v2.5.6：默认音源改 B站，分类落其「热门推荐」（hot）。
    @State private var selectedCategoryId = "hot"
    /// v2.4.7 · 三段式：一级分段 id（榜单/评书/小说…），切换时二级 chip 与列表同步刷新。
    @State private var selectedGroupId = "recommend"
    /// v2.5.6 · 胶囊文案跟随所选二级分类：key = 段 id（悦听分类段用 group.id），
    /// value = 用户手动选中的二级分类名。未选中时胶囊显示段名，选中后显示分类名；
    /// 切源时整体清空。悦听「推荐」胶囊固定文案，不写此字典。
    @State private var manualLabels: [String: String] = [:]
    /// build 48 · 需求 1：搜索框聚焦态——历史搜索区「点击才显示」的显隐开关
    ///（聚焦 && 未输入 → 显示；失焦 / 输入中 / 搜索结果态 → 隐藏不占位）。
    /// build 41 教训评估：当时删 @FocusState 的根因是「聚焦翻转触发全 body
    /// 重渲染，键盘弹起时点书行的 NavigationLink 激活被同帧布局扰动丢弃」。
    /// b48 需求明确要求聚焦显隐，重新引入——但收焦动作仍走全局 window 级
    /// recognizer（resignFirstResponder，零额外重渲染），FocusState 只读显隐
    /// 不做收焦驱动；行导航回归由 DiscoverNavigationUITests A/B 真实点击守卫。
    @FocusState private var searchFieldFocused: Bool
    @State private var keyword = ""
    @State private var searchMode = false
    @Query private var favorites: [FavoriteModel]
    @Query private var listened: [HistoryModel]
    @State private var searchRevision = UUID()
    @State private var submitted = ""
    @State private var lastOpenedGroup: String?
    @State private var lastOpenedEdition: String?
    @State private var openedOrder: [String: Int] = [:]
    private func retrySources() {
        guard let container = appContainer, !isSearching else { return }
        let revision = searchRevision
        let searcher = AggregateSearcher(searcher: container.sourceRouter, enabledStore: container.sourceEnabledStore)
        let targets = searcher.enabledSources.filter { failedSources.contains(SourceRegistry.displayName(src: $0)) }
        let text = submitted
        isSearching = true
        Task { @MainActor in
            let outcome = await searcher.search(keyword: text, limitingTo: Set(targets))
            guard revision == searchRevision else { return }
            searchResults.append(contentsOf: outcome.albums)
            failedSources = outcome.failedSourceNames
            isSearching = false
        }
    }
    @State private var searchResults: [Album] = []
    @State private var isSearching = false
    @State private var searchError: String?
    /// build 21 · 反馈 5（Bug C）：逐源容错搜索——失败源收集并如实提示，不拖垮整体
    @State private var failedSources: [String] = []
    /// v2.5.0 · 发现页四色胶囊：音源蓝，分段依次为青/紫/橙（超出循环）。
    private static let capsuleColors: [Color] = [.teal, .purple, .orange, .blue]
    private func capsuleColor(at index: Int) -> Color {
        Self.capsuleColors[index % Self.capsuleColors.count]
    }

    /// build 21 · 反馈 7：发现页搜索框同步写入搜索历史
    private let historyStore = SearchHistoryStore()
    /// v1.4.3 · 需求 2：搜索历史展示（build 41 · 反馈 ① 收焦方式重构）：
    /// 此前由 FocusState 驱动——但 FocusState 状态翻转收焦会触发全 body 重渲染，
    /// 键盘弹起时点书行，「移除条件视图 + List 布局同帧扰动」会丢弃进行中的
    /// NavigationLink 行激活（四轮手势挂点修复无效的真根因，搜索页用 UIKit
    /// resignFirstResponder 零重渲染所以从未出问题）。build 41 删除 FocusState，
    /// 显隐改为 keyword 驱动：keyword 为空且非搜索结果态显示历史，输入中或
    /// 提交搜索（searchResultsContent 占位）即隐藏。
    /// build 27：发现页搜索历史展示（页内变更即时刷新；形态参考 SearchScreen.historySection）
    @State private var history: [String] = []
    /// build 41 · 反馈 ①：删除 FocusState——收焦统一走 UIKit resignFirstResponder
    ///（零重渲染，不打断进行中的 NavigationLink 行激活）。历史区块显隐改由
    /// keyword 驱动（见 history 声明处注释）。
    /// 浏览区当前音源（听友FM / B站 / 悦听），v2.5.6 默认 B站（站点数据实时变化）
    @State private var browseSource = SourceRegistry.BILI

    let onOpenAlbum: (Int64) -> Void
    let onOpenPlayer: () -> Void

    /// 浏览区可选音源——听友FM（主源，始终在列）+
    /// B站 / 悦听（「我的→音源管理」开关关闭时不出现在选择器中，默认开）。
    /// v2.0.4：补入悦听——v2.0.2 已接通其分类/搜索/播放链路，但本下拉列表
    /// 长期遗漏该源，导致发现页无法切换到悦听分类。
    private var browseSources: [(id: String, name: String)] {
        // v2.1.3：从 SourceRegistry.discoverSources 统一派生——新增音源只需
        // 在注册表登记一次，发现页下拉自动可选，杜绝逐源手写遗漏（蜻蜓FM 教训）。
        // 主源听友FM 始终在列；其余受「我的→音源管理」开关控制。
        // v2.2.6：派生后经 visibleDiscoverSources 按启动授权快照过滤（旧守卫保留字面串）。
        // SourceRegistry.discoverSources.compactMap → visibleDiscoverSources.compactMap
        SourceRegistry.visibleDiscoverSources.compactMap { src in
            let enabled = src == SourceRegistry.TINGYOU ||
                (appContainer?.sourceEnabledStore.isEnabled(src) ?? true)
            guard enabled else { return nil }
            return (src, SourceRegistry.displayName(src: src))
        }
    }

    /// 当前浏览音源显示名（源被开关下线后仍能显示原名，回落由 onAppear 处理）
    private var browseSourceName: String {
        browseSources.first(where: { $0.id == browseSource })?.name
            ?? SourceRegistry.displayName(src: browseSource)
    }

    /// v2.4.7 · 三段式：当前音源的分段清单，默认取第一段。
    private var groups: [DiscoverGroup] {
        DiscoverCatalog.groups(for: browseSource)
    }

    private var selectedGroup: DiscoverGroup? {
        groups.first(where: { $0.id == selectedGroupId }) ?? groups.first
    }

    /// 当前段的二级分类清单（原始分类结构）
    private var categories: [DiscoverCategory] {
        selectedGroup?.categories ?? []
    }

    private var selectedCategory: DiscoverCategory? {
        categories.first(where: { $0.id == selectedCategoryId })
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                // Search bar
                HStack(spacing: 12) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    // build 48 · 需求 1：搜索框抽为叶子视图——焦点态的「读」收敛
                    // 到 DiscoverSearchField / DiscoverHistoryGate 两个叶子内，
                    // DiscoverScreen.body 自身不读 searchFieldFocused：
                    // 焦点翻转只重渲染叶子，不波及书库 List 的行激活
                    //（build 41 真机回归根因：全 body 重渲染丢弃行导航激活）。
                    DiscoverSearchField(
                        keyword: $keyword,
                        focused: $searchFieldFocused,
                        onSubmit: { performSearch() }
                    )
                    if !keyword.isEmpty {
                        Button(action: {
                            searchRevision = UUID()
                            keyword = ""
                            submitted = ""
                            lastOpenedGroup = nil
                            lastOpenedEdition = nil
                            openedOrder = [:]
                            searchMode = false
                            searchResults = []
                        }) {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.horizontal, 18)
                // build 46 · 反馈 2（布局）：搜索栏内外纵向 padding 8 → 4——
                // 压缩「发现」大标题与搜索栏、搜索栏与历史区之间的留白
                //（真机反馈：搜索框整体上移、压缩顶部空白）。
                // v2.0.1 · 需求 3：搜索框留白与间距放大 1.5 倍（4→6 / 12→18 / 圆角 10→14）
                .padding(.vertical, 6)
                .background(Color(.systemGray6))
                .clipShape(RoundedRectangle(cornerRadius: 14))
                .padding(.horizontal)
                .padding(.vertical, 6)
                // build 45 · 反馈 4：此前的「搜索栏容器 simultaneousGesture +
                // 间距区 onTapGesture」两处局部收焦挂载已删除——全局收键盘改走
                // window 级 UIKit recognizer（GlobalKeyboardDismiss，
                // cancelsTouchesInView=false 不吞事件），不再需要局部挂载。

                // build 41 · 反馈 ① 注释（build 43 更新；build 45 全局化）：
                // 容器级 tap 手势被 build 42 CI 六用例证伪（杀死 List 行
                // NavigationLink 激活）。build 45 起收焦不再依赖任何局部手势：
                // ① List 滚动收焦：scrollDismissesKeyboard(.immediately)（保留）；
                // ② 全局点空白收焦：window 级 UITapGestureRecognizer +
                //    endEditing（cancelsTouchesInView=false，不吞行点击事件）；
                // ③ 行点击：导航 push 本身收键盘（iOS 默认行为，无需代码）。
                if searchMode && !keyword.isEmpty {
                    searchResultsContent
                } else {
                    // build 48 · 需求 1：历史搜索区「点击才显示」——仅当搜索框
                    // 聚焦且未输入关键词时挂载（失焦/输入中/搜索结果态均不显示、
                    // 不占位）。挂载条件读在 DiscoverHistoryGate 叶子内，
                    // 主视图 body 不读焦点态（build 41 教训：焦点翻转引发的
                    // 重渲染必须局限在叶子，不能波及书库行导航激活）。
                    DiscoverHistoryGate(
                        focused: $searchFieldFocused,
                        keywordIsEmpty: keyword.isEmpty,
                        content: historySection
                    )
                    libraryContent
                }
            }
            .navigationDestination(for: EditionGroup.self) { group in
                Group {
                    if group.books.count > 1 {
                        editionList(group.books)
                    } else {
                        AlbumScreen(album: group.first)
                    }
                }
                .onAppear {
                    // 原始搜索列表保留在导航栈中。后到的书追加到列表末尾。
                    lastOpenedGroup = group.id
                    let visible = EditionGroup.results(searchResults, matching: submitted, preserving: openedOrder)
                    openedOrder = Dictionary(uniqueKeysWithValues: visible.enumerated().map { ($0.element.id, $0.offset) })
                }
            }
            .toolbar(.hidden, for: .navigationBar)
            .onAppear {
                history = historyStore.all
                // v1.4.1：音源管理开关可能已变化——当前浏览源被关闭时回落主源
                if browseSource != SourceRegistry.TINGYOU,
                   !browseSources.contains(where: { $0.id == browseSource }) {
                    browseSource = SourceRegistry.TINGYOU
                    manualLabels = [:]
                    selectedCategoryId = DiscoverCatalog.categories(for: SourceRegistry.TINGYOU).first?.id ?? "recommend"
                    selectedGroupId = DiscoverCatalog.groups(for: SourceRegistry.TINGYOU).first?.id ?? "rank"
                    Task { await loadCurrent() }
                }
            }
        }
        // v1.4.2 · 悦听安全验证迁移 → build 45 · 反馈 3：悦听（ytysxs）全链摘除——
        // verifyHint / verify sheet / AntibotException 闭环整体删除
        //（不再有反爬验证源，存量悦听书播放走 describePlaybackError 提示）。
    }

    // MARK: - 搜索历史（build 27：发现页可达展示）

    /// 「最近搜索」区块（build 36 · 反馈 3 返修）：条目改为不滚动的自适应换行
    /// 胶囊 chip 流式排布（LazyVGrid adaptive，一行放不下自动折到下一行）——
    /// 点 chip 主体直接填入并搜索、尾部 xmark 单条删除、一键清空保留；
    /// 交互不变，仅纵向列表 → 多行自适应排布。
    @ViewBuilder
    private var historySection: some View {
        if !history.isEmpty {
            // build 44 · 反馈 4（历史搜索「依旧被截断」）→ build 45 · 反馈 2 返修：
            // b44 把 chip 文字改成 fixedSize(horizontal: false, vertical: true)
            //（允许宽度任意压缩）+ 去 lineLimit——LazyVGrid adaptive(minimum: 44)
            // 顺势把 chip 压到 44pt 单字宽，逐字竖排、模糊不可读（真机 b44 截图，
            // b44 自引入回归）。
            // build 45 修复：对齐 SearchScreen.historySection 的既有线上形态
            //（build 36 以来无截断/无竖排投诉）：Text lineLimit(1) + chip 整体
            // .fixedSize()——chip 报告完整固有宽度（长词单行完整显示不截断，
            // b44 反馈 4 的诉求保留），grid 列宽自适应、一行放不下整颗 chip
            // 折到下一行（多行流式排布，b44 反馈 4 的另一半诉求保留）。
            // build 48 · 需求 1（历史搜索全面显示）：删除 b47 的「≤8 条自然高度
            // / >8 条 ScrollView 160pt 限高」截断分支——历史条目无论多少一律
            // 全量换行显示（chip 流式排布自增高，不截断、不出现内嵌滚动）。
            historyList
        }
    }

    /// 历史区内容（标题行 + chip 流式网格）——build 47 从 ScrollView 拆出、
    /// build 48 起为全量渲染的唯一实现（截断分支已删）。
    private var historyList: some View {
        // build 44 · 反馈 4（历史搜索「依旧被截断」）→ build 45 · 反馈 2 返修：
        // b44 把 chip 文字改成 fixedSize(horizontal: false, vertical: true)
        //（允许宽度任意压缩）+ 去 lineLimit——LazyVGrid adaptive(minimum: 44)
        // 顺势把 chip 压到 44pt 单字宽，逐字竖排、模糊不可读（真机 b44 截图，
        // b44 自引入回归）。
        // build 45 修复：对齐 SearchScreen.historySection 的既有线上形态
        //（build 36 以来无截断/无竖排投诉）：Text lineLimit(1) + chip 整体
        // .fixedSize()——chip 报告完整固有宽度（长词单行完整显示不截断，
        // b44 反馈 4 的诉求保留），grid 列宽自适应、一行放不下整颗 chip
        // 折到下一行（多行流式排布，b44 反馈 4 的另一半诉求保留）。
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("最近搜索")
                    .font(.subheadline.bold())
                Spacer()
                Button("清空") {
                    historyStore.clear()
                    history = []
                }
                .font(.caption)
            }
            // build 49 · 问题 2（历史搜索词条重叠）：LazyVGrid adaptive 等宽列
            // → FlowLayout 流式布局。根因：adaptive 列宽按「可用宽 ÷ (44+8)」
            // 等宽切列（~53pt/列），chip 带 .fixedSize() 报告完整固有宽度
            //（「凡人修仙传」~130pt），超出列宽即以列锚点溢出渲染——相邻列
            // chip 横向叠压（真机取证：两颗词条叠进同一胶囊、只露一个删除钮）。
            // FlowLayout 逐 chip 按固有宽度累进放置，折行由累进坐标唯一决定，
            // 数学上不可能重叠；水平 8 / 垂直 6 对齐原 LazyVGrid 的列距行距。
            // chip 自身形态（lineLimit(1) + 整体 .fixedSize() 横排）不变——
            // b44 竖排回归防线（Build45FeedbackTests 守卫）继续生效。
            FlowLayout(horizontalSpacing: 8, verticalSpacing: 6) {
                ForEach(history, id: \.self) { kw in
                    // chip 主体点选 = 填入并直接搜索；尾部 xmark 独立按钮 = 单条删除
                    HStack(spacing: 4) {
                        Button {
                            keyword = kw
                            performSearch()
                        } label: {
                            Text(kw)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                        }
                        .buttonStyle(.pressable)
                        Button {
                            historyStore.remove(kw)
                            history = historyStore.all
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(Color(.systemGray3))
                                .font(.caption)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(Color(.systemGray5)))
                    .fixedSize()
                }
            }
        }
        .padding(.horizontal)
        // build 47：纵向 padding 4——历史区与搜索栏之间、历史区与书库分类栏
        // 之间各 4pt，合计 8pt ≤16pt（标准列表分区级间距）。
        .padding(.vertical, 4)
    }

    /// v1.4.1：按所选音源加载——听友FM 走 rank 榜单（沿用 DiscoverViewModel.tingyouRank）；
    /// B站 / 59听书网走分类路由（LoadTarget.category → SourceRouter.discoverCategory），
    /// 两源共用现有的翻页 / 加载更多 / 失败重试机制。
    private func loadCurrent() async {
        // v2.5.5：悦听「推荐」为 hot 伪分类（热度索引），不属于任何 DiscoverGroup，
        // 直通 category 路由；其余源沿用 selectedCategory。
        if browseSource == SourceRegistry.YTYSXS && selectedCategoryId == "hot" {
            await viewModel.load(target: .category(src: browseSource, categoryId: "hot"))
            return
        }
        guard let cat = selectedCategory else { return }
        // v2.4.7：统一走 category 路由——SourceRouter 对听友 c 编码走 category 真分类、
        // 榜单 section 走 rank；其余源按各自路由。段切换与主按钮共用此入口。
        await viewModel.load(target: .category(src: browseSource, categoryId: cat.id))
    }

    /// v1.4.1：切换浏览音源——分类重置为该源第一个，列表重新加载；
    /// build 48 · 需求 2：折叠面板删除后无需收起动作，categories 计算
    /// 属性随 browseSource 变化自动刷新标签栏。
    private func switchBrowseSource(_ src: String) {
        guard src != browseSource else { return }
        // v2.5.8：每次切到 B站音源换一组热门大IP混排
        if src == SourceRegistry.BILI { BiliHotIPs.rotate() }
        browseSource = src
        // v2.5.6：切源清空手动选中的分类文案，胶囊回到段名默认态
        manualLabels = [:]
        selectedCategoryId = DiscoverCatalog.categories(for: src).first?.id ?? ""
        // v2.4.7：切源重置到第一段的第一项（categories 展平首项即第一段首项）。
        selectedGroupId = DiscoverCatalog.groups(for: src).first?.id ?? ""
        // v2.5.5：悦听默认落「推荐」热度榜（hot 伪分类）。
        if src == SourceRegistry.YTYSXS {
            selectedCategoryId = "hot"
            selectedGroupId = "hot"
        }
        Task { await loadCurrent() }
    }

    /// v2.5.4：首屏加载完成后预热其余已启用音源的首个分类首页，
    /// 用户切换音源时命中内存缓存，避免「点一下转半天」。
    private func prewarmBrowseSources() async {
        let targets = browseSources.compactMap { src -> DiscoverViewModel.LoadTarget? in
            guard src.id != browseSource else { return nil }
            if src.id == SourceRegistry.YTYSXS {
                return .category(src: src.id, categoryId: "hot")
            }
            guard let cat = DiscoverCatalog.categories(for: src.id).first else { return nil }
            return .category(src: src.id, categoryId: cat.id)
        }
        guard !targets.isEmpty else { return }
        await viewModel.prewarm(targets: targets)
    }

    @ViewBuilder
    private var failedSourceFooter: some View {
        if isSearching {
            ProgressView().frame(maxWidth: .infinity)
        } else if !failedSources.isEmpty {
            HStack {
                Text("\(failedSources.joined(separator: "、"))暂不可用")
                    .font(.footnote).foregroundStyle(.secondary)
                Spacer()
                Button("重试失败音源") { retrySources() }.buttonStyle(.borderless)
            }
            .frame(minHeight: 44)
        }
    }

    @ViewBuilder
    private var searchResultsContent: some View {
        if isSearching && searchResults.isEmpty {
            Spacer()
            ProgressView()
            Spacer()
        } else if let error = searchError, searchResults.isEmpty {
            Spacer()
            VStack(spacing: 12) {
                Text("暂时无法搜索").font(.headline)
                Text(error).foregroundStyle(.secondary).multilineTextAlignment(.center)
                Button("重新搜索") { performSearch() }.buttonStyle(.bordered)
            }
            .padding(.horizontal)
            Spacer()
        } else if searchResults.isEmpty {
            Spacer()
            Text("没有找到「\(submitted)」相关的有声书").foregroundStyle(.secondary)
            Spacer()
            failedSourceFooter.padding(.horizontal).padding(.bottom, 72)
        } else {
            let groups = EditionGroup.results(searchResults, matching: submitted, preserving: openedOrder)
            List {
                ForEach(Array(groups.enumerated()), id: \.element.id) { idx, group in
                    NavigationLink(value: group) {
                        resultLabel(group.first, versions: group.books.count)
                    }
                    .accessibilityIdentifier("discover_search_row_\(idx)")
                    .listRowBackground(selectionBackground(lastOpenedGroup == group.id))
                }
                failedSourceFooter
            }
            .id(searchRevision)
            .listStyle(.plain)
            .contentMargins(.bottom, 72, for: .scrollContent)
            .scrollDismissesKeyboard(.immediately)
        }
    }

    private func selectionBackground(_ selected: Bool) -> some View {
        RoundedRectangle(cornerRadius: 12)
            .fill(selected ? Color.accentColor.opacity(0.09) : Color.clear)
            .padding(.horizontal, 8)
    }

    private func editionList(_ books: [Album]) -> some View {
        List(books, id: \.listeningKey) { book in
            NavigationLink {
                AlbumScreen(album: book)
                    .onAppear { lastOpenedEdition = book.listeningKey }
            } label: {
                resultLabel(book)
            }
            .accessibilityIdentifier("discover_edition_\(book.listeningKey)")
            .listRowBackground(selectionBackground(lastOpenedEdition == book.listeningKey))
        }
        .listStyle(.plain)
        .contentMargins(.bottom, 72, for: .scrollContent)
        .navigationTitle("选择版本")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func resultLabel(_ book: Album, versions: Int = 1) -> some View {
        DiscoverResultLabel(
            book: book,
            versions: versions,
            favorite: favorites.contains { $0.src == book.source && $0.albumId == book.albumId },
            listened: listened.contains { $0.src == book.source && $0.albumId == book.albumId }
        )
    }

    @ViewBuilder
    private var libraryContent: some View {
        // build 21 · 反馈 6 的分类折叠面板已在 build 48 · 需求 2 删除——
        // 「分类：热门推荐」入口按钮不再存在，横向分类标签栏常驻显示
        //（沿用原展开态样式：选中粗体主色 / 未选中次级色，横向滚动）；
        // 音源选择 Menu 迁至标签栏行首保留（听友FM 5 榜单分类 /
        // B站 BiliCategories 6 分类，悦听 10 分类；59听书网已下架）。
        // 分类数据源 categories 取自当前 browseSource——音源切换后
        // 标签栏随之刷新（switchBrowseSource 重置 selectedCategoryId）。
        VStack(spacing: 0) {
            // v2.5.0 · 四色胶囊标签：音源蓝 / 分段青紫橙，四个菜单整组居中，
            // 字号与搜索提示一致（.body），间距 10pt，文字与箭头 6pt。
            HStack(spacing: 10) {
                Menu {
                    ForEach(browseSources, id: \.id) { src in
                        Button {
                            switchBrowseSource(src.id)
                        } label: {
                            if src.id == browseSource {
                                Label(src.name, systemImage: "checkmark")
                            } else {
                                Text(src.name)
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Text(browseSourceName)
                            .font(.body)
                            .fontWeight(.semibold)
                        Image(systemName: "chevron.down")
                            .font(.footnote)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color.blue.opacity(0.12))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(Color.blue.opacity(0.35), lineWidth: 0.5)
                    )
                    .foregroundStyle(Color.blue)
                }
                .fixedSize()
                // v2.5.5：悦听一级只留「推荐 / 分类」两胶囊，连同音源共 3 项，
                // 沿用四色胶囊样式（居中 / fixedSize / 不滚动），不再超屏。
                if browseSource == SourceRegistry.YTYSXS {
                    Menu {
                        Button {
                            selectedGroupId = "hot"
                            selectedCategoryId = "hot"
                            // v2.5.6：回推荐时清空分类胶囊文案，使其回到「分类」默认态
                            manualLabels["ytysxs-category"] = nil
                            Task { await loadCurrent() }
                        } label: {
                            Label("热门推荐", systemImage: selectedCategoryId == "hot" ? "checkmark" : "flame")
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Text("推荐")
                                .font(.body)
                                .fontWeight(selectedCategoryId == "hot" ? .semibold : .regular)
                            Image(systemName: "chevron.down")
                                .font(.footnote)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.teal.opacity(0.12))
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .stroke(Color.teal.opacity(selectedCategoryId == "hot" ? 0.5 : 0.3), lineWidth: 0.5)
                        )
                        .foregroundStyle(Color.teal)
                    }
                    .fixedSize()
                    // v2.5.6：分类胶囊单级扁平 10 个详细类（去掉原嵌套 Menu 的三级结构），
                    // 选中后胶囊文案跟随所选分类名（默认「分类」）。
                    Menu {
                        ForEach(groups.flatMap { $0.categories }) { cat in
                            Button {
                                selectedGroupId = groups.first(where: { $0.categories.contains(cat) })?.id ?? ""
                                selectedCategoryId = cat.id
                                // v2.5.7：互斥——悦听分类同样只保留当前选中标签
                                manualLabels = [:]
                                manualLabels["ytysxs-category"] = cat.name
                                Task { await loadCurrent() }
                            } label: {
                                if selectedCategoryId == cat.id {
                                    Label(cat.name, systemImage: "checkmark")
                                } else {
                                    Text(cat.name)
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Text(manualLabels["ytysxs-category"] ?? "分类")
                                .font(.body)
                                .fontWeight(selectedCategoryId != "hot" ? .semibold : .regular)
                            Image(systemName: "chevron.down")
                                .font(.footnote)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.teal.opacity(0.12))
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .stroke(Color.teal.opacity(selectedCategoryId != "hot" ? 0.5 : 0.3), lineWidth: 0.5)
                        )
                        .foregroundStyle(Color.teal)
                    }
                    .fixedSize()
                } else {
                    // 其它音源：沿用原分级胶囊（榜单/评书/小说…）。
                    ForEach(Array(groups.enumerated()), id: \.element.id) { index, group in
                        Menu {
                            ForEach(group.categories) { cat in
                                Button {
                                    selectedGroupId = group.id
                                    selectedCategoryId = cat.id
                                    // v2.5.7：互斥——选本胶囊二级项时清空其余胶囊标签，
                                    // 其他一级分类恢复默认段名（音源胶囊固定，切源仍全清）。
                                    manualLabels = [:]
                                    // v2.5.6：记录该段所选分类名，胶囊文案随之显示
                                    manualLabels[group.id] = cat.name
                                    Task { await loadCurrent() }
                                } label: {
                                    if selectedGroupId == group.id && selectedCategoryId == cat.id {
                                        Label(cat.name, systemImage: "checkmark")
                                    } else {
                                        Text(cat.name)
                                    }
                                }
                            }
                        } label: {
                            HStack(spacing: 6) {
                                // v2.5.6：默认显示段名，手动选过二级分类后显示该分类名
                                Text(manualLabels[group.id] ?? group.name)
                                    .font(.body)
                                    .fontWeight(selectedGroupId == group.id ? .semibold : .regular)
                                Image(systemName: "chevron.down")
                                    .font(.footnote)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(capsuleColor(at: index).opacity(0.12))
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8)
                                    .stroke(capsuleColor(at: index).opacity(selectedGroupId == group.id ? 0.5 : 0.3), lineWidth: 0.5)
                            )
                            .foregroundStyle(capsuleColor(at: index))
                        }
                        .fixedSize()
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.horizontal)
            .padding(.vertical, 8)

            if let error = viewModel.loadError {
                VStack(spacing: 12) {
                    Spacer()
                    Text(error).foregroundStyle(.secondary)
                    Button("重试") { Task { await loadCurrent() } }
                    Spacer()
                }
                // build 45 · 反馈 4：b43 的加载错误占位区收焦挂载已删除——
                // 全局 window 级 recognizer 兜底（sim 删除后「重试」Button 照常）。
            } else {
                ScrollView {
                    BookGrid {
                    // build 42 · 任务一：行 identifier 供 DiscoverNavigationUITests
                    // 真实点击复现「点书不导航」——冷启动场景（用例 A）即点击
                    // discover_album_row_0，断言 AlbumScreen 推入。
                    ForEach(Array(viewModel.albums.enumerated()), id: \.element.id) { idx, album in
                        NavigationLink {
                            AlbumScreen(album: album)
                        } label: {
                            BookTile(book: album)
                        }.buttonStyle(.plain)
                        .accessibilityIdentifier("discover_album_row_\(idx)")
                    }
                    }.padding(.horizontal).padding(.bottom, 72)
                    if viewModel.loadMoreFailed {
                        // build 24（存量 P2）：加载更多失败的轻量反馈——不弹窗打断，
                        // 列表尾部一行提示 + 重试入口（成功后回到自动加载态）
                        HStack(spacing: 8) {
                            Text("加载更多失败").font(.caption).foregroundStyle(.orange)
                            Button("重试") { Task { await viewModel.loadMore() } }
                                .font(.caption)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                    } else if viewModel.hasMore {
                        ProgressView()
                            .onAppear {
                                Task { await viewModel.loadMore() }
                            }
                    }
                }
                // v2.4.2：下拉刷新——用户可主动更新榜单，不必等启动静默刷新。
                .refreshable { await loadCurrent() }
                .scrollDismissesKeyboard(.immediately)
                // build 41：List 本体不挂手势——收焦统一由内容区外层容器级
                // simultaneousGesture 处理（同 searchResultsContent）。
            }
        }
        .task {
            if let container = appContainer {
                viewModel.attach(apiClient: container.apiClient,
                                 sourceRouter: container.sourceRouter)
            }
            // v2.1.3：改用非结构化 Task 发起首屏加载——SwiftUI `.task` 在冷启动
            // 视图重渲染/切 Tab 时会取消其结构化 Task，连带 URLSession 请求抛
            // URLError.cancelled(-999)，UI 显示「加载失败：cancelled」须手动重试。
            // 非结构化 Task 不继承父取消，配合 ViewModel 的 cancelled 重试兜底。
            Task {
                if viewModel.albums.isEmpty || viewModel.loadError != nil {
                    await loadCurrent()
                }
                await prewarmBrowseSources()
            }
        }
    }

    /// build 41 · 收焦实现（build 43 沿用）：UIKit resignFirstResponder 零重渲染。
    /// build 45 · 反馈 4：五处局部挂载全删后已无调用点，方法一并移除——
    /// 全局收焦走 GlobalKeyboardDismiss（window 级 endEditing）。

    /// build 22 · 对齐安卓：聚合搜索读 SourceEnabledStore 启用集（与搜索页同一套 AggregateSearcher）。
    private func performSearch() {
        let kw = keyword.trimmingCharacters(in: .whitespaces)
        guard !kw.isEmpty else { return }
        guard let container = appContainer else { return }

        submitted = kw
        lastOpenedGroup = nil
        lastOpenedEdition = nil
        openedOrder = [:]
        searchMode = true
        isSearching = true
        searchError = nil
        failedSources = []
        searchResults = []
        historyStore.add(kw)
        history = historyStore.all

        let revision = UUID()
        searchRevision = revision
        // build 27（闪退修复）：Task 闭包内直接改 @State 属非主线程改状态（未定义行为，
        // 录屏中验证流程触发崩溃疑似此因）——显式 @MainActor 隔离整块搜索状态更新。
        Task { @MainActor in
            guard revision == searchRevision else { return }
            let searcher = AggregateSearcher(
                searcher: container.sourceRouter,
                enabledStore: container.sourceEnabledStore)
            if searcher.enabledSources.isEmpty {
                searchResults = []
                failedSources = []
                isSearching = false
                searchError = "请先在「我的 → 音源管理」启用音源"
                return
            }
            // build 51 · P1-1（质检必修）：增量回填——先到的源先上屏
            let outcome = await searcher.search(keyword: kw) { partial in
                guard revision == searchRevision else { return }
                searchResults = partial.albums
                failedSources = partial.failedSourceNames
            }
            guard revision == searchRevision else { return }
            searchResults = outcome.albums
            failedSources = outcome.failedSourceNames
            isSearching = false
            if outcome.allFailed {
                searchError = "所有已启用的音源均不可用"
            }
        }
    }

    // MARK: - build 48 · 需求 1：焦点态隔离叶子视图

    /// 搜索框叶子视图（焦点态绑定收口点）。
    ///
    /// build 41 真机回归：@FocusState 状态翻转触发 DiscoverScreen 全 body
    /// 重渲染，丢弃进行中的 NavigationLink 行激活（点书无反应）。b48 需求
    /// 明确要求「聚焦才显示历史区」，故保留 @FocusState，但把焦点态的读写
    /// 全部隔离在本视图与 DiscoverHistoryGate 两个叶子内——DiscoverScreen.body
    /// 只写不读焦点态，焦点翻转的重渲染范围止于叶子，不波及书库行激活。
    private struct DiscoverSearchField: View {
        @Binding var keyword: String
        @FocusState.Binding var focused: Bool
        let onSubmit: () -> Void

        var body: some View {
            TextField("搜索书名 / 作者 / 主播", text: $keyword)
                .submitLabel(.search)
                // build 42 · 任务一：XCUITest 点击探针（DiscoverNavigationUITests 定位用）
                .accessibilityIdentifier("discover_search_field")
                // build 48 · 需求 1：聚焦态绑定——仅驱动历史搜索区显隐；
                // 收焦动作本身仍走全局 window 级 recognizer，不由此处驱动。
                .focused($focused)
                .onSubmit {
                    onSubmit()
                }
        }
    }

    /// 历史搜索区显隐门卫（叶子视图 · 焦点读隔离）。
    ///
    /// 仅「聚焦 && 关键词为空」渲染历史内容，否则完全不渲染（不占位）。
    /// 焦点态以 FocusState.Binding 下传——只有本视图读焦点，主视图不读。
    private struct DiscoverHistoryGate<Content: View>: View {
        @FocusState.Binding var focused: Bool
        let keywordIsEmpty: Bool
        let content: Content

        var body: some View {
            if focused && keywordIsEmpty {
                content
            }
        }
    }
}

struct EditionGroup: Identifiable, Hashable {
    let id: String
    let first: Album
    var books: [Album]

    static func results(_ albums: [Album], matching keyword: String,
                        preserving order: [String: Int] = [:]) -> [EditionGroup] {
        func score(_ book: Album) -> Int {
            if book.title == keyword { return 4 }
            if book.title.contains(keyword) { return 3 }
            if book.author == keyword { return 2 }
            if book.teller == keyword { return 1 }
            return 0
        }
        let ranked = make(albums.sorted { score($0) > score($1) })
        guard !order.isEmpty else { return ranked }
        return ranked.sorted { (order[$0.id] ?? Int.max) < (order[$1.id] ?? Int.max) }
    }

    static func make(_ albums: [Album]) -> [EditionGroup] {
        var result: [EditionGroup] = []
        var indices: [String: Int] = [:]
        var seen: Set<String> = []
        for book in albums where seen.insert(book.listeningKey).inserted {
            let title = book.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let author = (book.author ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let unknown = title.isEmpty || ["", "未知", "未知作者", "佚名", "无"].contains(author)
            let key = unknown ? "id:" + book.listeningKey : "work:\(title.count):\(title):\(author)"
            if let n = indices[key] {
                result[n].books.append(book)
            } else {
                indices[key] = result.count
                result.append(EditionGroup(id: key, first: book, books: [book]))
            }
        }
        return result
    }
}

private struct DiscoverResultLabel: View {
    let book: Album
    let versions: Int
    let favorite: Bool
    let listened: Bool

    private var narrator: String? {
        [book.teller, book.author]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
    }

    private var details: String {
        var parts = [SourceRegistry.displayName(src: book.source)]
        if let count = book.chapterCount { parts.append("\(count) 集") }
        if book.status == 0 { parts.append("已完结") }
        if book.source == SourceRegistry.YTYSXS, let views = book.playCount, views > 0 {
            parts.append("\(views) 次浏览")
        }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: 12) {
            CoverImage(url: book.coverUrl, size: 70, source: book.source)
            VStack(alignment: .leading, spacing: 4) {
                Text(book.title).font(.body.weight(.semibold)).lineLimit(2)
                if let narrator {
                    Text(narrator).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
                Text(details).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if versions > 1 {
                badge("\(versions) 个版本", color: .accentColor)
            } else if favorite || listened {
                VStack(spacing: 4) {
                    if favorite { badge("已收藏", color: .secondary) }
                    if listened { badge("听过", color: .secondary) }
                }
            }
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
    }

    private func badge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background(color.opacity(0.1), in: RoundedRectangle(cornerRadius: 7))
            .lineLimit(2)
            .layoutPriority(1)
    }
}

#if DEBUG
#Preview("搜索结果") {
    List {
        DiscoverResultLabel(
            book: FavoriteModel(src: "tingyou", albumId: 1, title: "长安夜行录",
                                teller: "林间有声", chapterCount: 167).toAlbum(),
            versions: 1, favorite: true, listened: true
        )
        DiscoverResultLabel(
            book: FavoriteModel(src: "qingting", albumId: 2, title: "长安旧梦",
                                author: "星河", chapterCount: 96).toAlbum(),
            versions: 3, favorite: false, listened: false
        )
    }
    .listStyle(.plain)
}
#endif

struct AlbumRow: View {
    let album: Album
    var body: some View {
        HStack(spacing: 12) {
            CoverImage(url: album.coverUrl, size: 70, source: album.source)
            VStack(alignment: .leading, spacing: 4) {
                Text(album.title).lineLimit(2).font(.subheadline)
                if let author = album.author {
                    Text(author).lineLimit(1).font(.caption).foregroundStyle(.secondary)
                }
                Text([SourceRegistry.displayName(src: album.source), album.teller ?? ""].filter { !$0.isEmpty }.joined(separator: " · "))
                    .lineLimit(1).font(.caption).foregroundStyle(.secondary)
                if let count = album.chapterCount {
                    Text("\(count)集").font(.caption2).foregroundStyle(.secondary)
                }
                // v2.5.5：悦听热度榜显示站点浏览量。
                if album.source == SourceRegistry.YTYSXS, let views = album.playCount, views > 0 {
                    Text("\(views)次浏览").font(.caption2).foregroundStyle(.secondary)
                }
            }
            Spacer()
        }
        .padding(.vertical, 4)
    }
}
