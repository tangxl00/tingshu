import SwiftUI
import SwiftData
import Network
import UniformTypeIdentifiers

struct ShelfScreen: View {
    @Query(sort: \FavoriteModel.createdAt, order: .reverse) private var favorites: [FavoriteModel]
    @Query(sort: \HistoryModel.updatedAt, order: .reverse) private var histories: [HistoryModel]
    @AppStorage("shelf_layout") private var layout: Int = 0
    @State private var selectedTab = 0
    @State private var showClearConfirm = false
    @State private var showOnlineImport = false
    @State private var showNetDiskInfo = false
    @State private var onlineText = ""
    @State private var showDocumentPicker = false
    @State private var importMessage: String?
    @State private var showImportMessage = false
    /// build 48 · 需求 3：删除书架「导入」tab 及其空态页——importedContent /
    /// ImportedBookRow / ImportedBookGridItem / albumFromImported /
    /// openImportedAlbum / deleteImportedBooks / importedBooks @Query /
    /// navToAlbum 导航挂载随 tab 一并移除（ImportedBookModel 数据层保留，
    /// 外部导入 Menu 入口保留——见交付说明的边界备注）。
    @Environment(\.appContainer) private var container
    @Environment(\.modelContext) private var modelContext

    let onOpenPlayer: () -> Void
    var onDiscover: (() -> Void)? = nil
    @State private var showRanks = false
    @State private var unavailable = false
    @State private var resumeRequest = UUID()

    @State private var selectedBooks = Set<String>()
    @State private var groupName = ""
    @State private var groupDialog = false
    @State private var filter = "全部"
    @State private var groupFilter = ""
    @State private var sort = "添加时间"
    @State private var removed: [Album] = []
    @State private var checking = false
    @State private var updateText = ""
    @AppStorage("auto_updates") private var autoUpdates = false
    @AppStorage("wifi_only") private var wifiOnly = true
    @AppStorage("cache_updates") private var cacheUpdates = false
    private let settings = UserDefaults.standard
    private var visibleBooks: [FavoriteModel] {
        _ = ListeningLibrary.shared.revision
        let lookup = Dictionary(histories.map { ($0.toAlbum().listeningKey,$0) }, uniquingKeysWith: { a, _ in a })
        return favorites.filter { f in
            let key = f.toAlbum().listeningKey
            if !groupFilter.isEmpty { return settings.string(forKey: "group_"+key) == groupFilter }
            let total = max(settings.integer(forKey: "total_"+key), f.chapterCount ?? 0)
            let done = total > 0 && ListeningLibrary.shared.completed(key).count >= total
            switch filter {
            case "在听": return lookup[key] != nil && !done
            case "待听": return lookup[key] == nil && !done
            case "已听完": return done
            case "隐藏已听完": return !done
            case "追更": return settings.integer(forKey: "new_"+key) > 0
            default: return true
            }
        }.sorted { a,b in
            let x = a.toAlbum().listeningKey, y = b.toAlbum().listeningKey
            let pin = settings.bool(forKey: "pin_"+x)
            if pin != settings.bool(forKey: "pin_"+y) { return pin }
            if sort == "书名" { return a.title.localizedStandardCompare(b.title) == .orderedAscending }
            if sort == "最近收听" { return (lookup[x]?.updatedAt ?? 0) > (lookup[y]?.updatedAt ?? 0) }
            return a.createdAt > b.createdAt
        }
    }
    private func organize(_ option: String, _ value: Any) {
        for key in selectedBooks { settings.set(value, forKey: option+"_"+key) }
        selectedBooks.removeAll()
        ListeningLibrary.shared.revision += 1
    }
    private func select(_ key: String) {
        if !selectedBooks.insert(key).inserted { selectedBooks.remove(key) }
    }
    private var shelfControls: some View {
        let groups = Set(favorites.compactMap { settings.string(forKey: "group_"+$0.toAlbum().listeningKey) }.filter { !$0.isEmpty })
        return HStack {
            Menu(groupFilter.isEmpty ? filter : groupFilter) {
                ForEach(["全部","待听","在听","已听完","隐藏已听完","追更"],id:\.self) { name in
                    Button(name) { filter = name; groupFilter = "" }
                }
                ForEach(groups.sorted(), id:\.self) { name in Button(name) { groupFilter = name } }
            }
            Menu(sort) {
                ForEach(["添加时间","最近收听","书名"],id:\.self) { name in Button(name) { sort = name } }
            }
            Spacer()
            if selectedBooks.isEmpty {
                Menu { Button("本地导入") { showDocumentPicker = true }; Button("网页导入") { showOnlineImport = true } } label: { Image(systemName:"plus") }
            } else {
                Menu("管理 \(selectedBooks.count) 本") {
                    Button("新建分组") { groupName = ""; groupDialog = true }
                    ForEach(groups.sorted(),id:\.self) { name in Button(name) { organize("group",name) } }
                    Button("移出分组") { organize("group","") }
                    Button("置顶") { organize("pin",true) }
                    Button("取消置顶") { organize("pin",false) }
                    Button("取消选择") { selectedBooks.removeAll() }
                }
            }
        }.padding(.horizontal).padding(.vertical,6)
        .alert("新建分组",isPresented:$groupDialog) {
            TextField("分组名称",text:$groupName)
            Button("移入") { organize("group",String(groupName.trimmingCharacters(in:.whitespaces).prefix(16))) }
            Button("取消", role:.cancel) {}
        }
    }
    private func cell(_ f: FavoriteModel, grid: Bool) -> some View {
        let key = f.toAlbum().listeningKey
        let count = settings.integer(forKey: "new_"+key)
        return VStack(alignment: .leading) {
            if count > 0 { Text("新增 \(count) 集").font(.caption).foregroundStyle(Color.accentColor) }
            if settings.bool(forKey: "pin_"+key) { Label("置顶",systemImage:"pin.fill").font(.caption) }
            if selectedBooks.isEmpty {
                NavigationLink { AlbumScreen(album: f.toAlbum()) } label: {
                    if grid { FavoriteGridItem(favorite:f,history:historyForFavorite(f)) }
                    else { FavoriteRow(favorite:f,history:historyForFavorite(f)) }
                }.simultaneousGesture(LongPressGesture().onEnded { _ in select(key) })
            } else {
                Button { select(key) } label: { Label(f.title,systemImage:selectedBooks.contains(key) ? "checkmark.circle.fill":"circle") }
            }
        }
    }
    private func onWifi() async -> Bool {
        if !wifiOnly { return true }
        return await withCheckedContinuation { continuation in
            let monitor = NWPathMonitor()
            monitor.pathUpdateHandler = { path in
                guard monitor.pathUpdateHandler != nil else { return }
                monitor.pathUpdateHandler = nil
                monitor.cancel()
                continuation.resume(returning: path.status == .satisfied && path.usesInterfaceType(.wifi))
            }
            monitor.start(queue: DispatchQueue(label:"listening.network"))
        }
    }
    @MainActor private func checkBooks() async {
        guard !checking, let container else { return }
        checking = true
        defer { checking = false }
        guard await onWifi() else { updateText = "等待 Wi-Fi 连接"; return }
        settings.set(Date().timeIntervalSince1970,forKey:"checked_at")
        let enabled = Set(container.sourceEnabledStore.enabledSearchSources())
        var failed = 0
        for book in favorites.map({ $0.toAlbum() }) where enabled.contains(book.source) {
            if Task.isCancelled { return }
            guard await onWifi() else { break }
            guard let list = try? await container.sourceRouter.chapters(src: book.source, albumId: book.albumId, detailPath:book.detailPath,forceRefresh:true), !list.isEmpty else { failed += 1; continue }
            let key = book.listeningKey
            let prior = settings.object(forKey:"total_"+key) as? Int ?? book.chapterCount ?? 0
            if prior > 0 && list.count > prior {
                settings.set(settings.integer(forKey:"new_"+key)+list.count-prior,forKey:"new_"+key)
                if cacheUpdates {
                    for chapter in list.dropFirst(prior).prefix(5) {
                        guard await onWifi() else { break }
                        await container.playbackManager.cacheUpdate(book, chapter: chapter, wifiOnly: wifiOnly)
                    }
                }
            }
            settings.set(max(prior,list.count),forKey:"total_"+key)
        }
        ListeningLibrary.shared.revision += 1
        updateText = failed > 0 ? "已检查，\(failed) 本暂不可用" : "已检查收藏"
    }
    private var updates: some View {
        Section("收藏追更") {
            HStack {
                Button(checking ? "检查中…" : "检查更新") { Task { await checkBooks() } }.disabled(checking)
                Spacer()
                Menu("设置") {
                    Toggle("启动时自动检查",isOn:$autoUpdates)
                    Toggle("仅 Wi-Fi",isOn:$wifiOnly)
                    Toggle("缓存新章（每本最多 5 章）",isOn:$cacheUpdates)
                }
            }.buttonStyle(.borderless)
            if !updateText.isEmpty { Text(updateText).font(.caption) }
            ForEach(favorites.filter { settings.integer(forKey:"new_"+$0.toAlbum().listeningKey) > 0 }) { f in
                NavigationLink { AlbumScreen(album:f.toAlbum()) } label: { Text("\(f.title) · 新增 \(settings.integer(forKey:"new_"+f.toAlbum().listeningKey)) 集") }
            }
        }
    }
    private var home: some View {
        List {
            if let recent = histories.first {
                Section("继续收听") {
                    Button {
                        if let pm = container?.playbackManager, pm.currentAlbum?.listeningKey == recent.toAlbum().listeningKey,
                           pm.isPlaying || (pm.currentChapterTitle == recent.chapterTitle && abs(pm.currentPositionMs - recent.positionMs) < 5000) {
                            if !pm.isPlaying { pm.play() }
                            onOpenPlayer()
                        } else { resumeHistory(recent) }
                    } label: {
                        HStack(spacing: 12) {
                            CoverImage(url: recent.coverUrl, size: 84, source: recent.src)
                            VStack(alignment: .leading, spacing: 6) {
                                Text(recent.albumTitle).font(.headline).lineLimit(2)
                                Text(recent.chapterProgressText).font(.caption).foregroundStyle(.secondary)
                                if recent.durationMs > 0 {
                                    ProgressView(value: min(1, max(0, Double(recent.positionMs) / Double(recent.durationMs))))
                                }
                            }
                            Spacer()
                            Image(systemName: "play.circle.fill").font(.largeTitle)
                        }.padding(.vertical, 8)
                    }.listRowBackground(Color.accentColor.opacity(0.1))
                }
            }
            Button { onDiscover?() } label: {
                Label("搜索书名、作者或主播", systemImage: "magnifyingglass")
            }
            if histories.count > 1 {
                Section("最近收听") {
                    ForEach(Array(histories.dropFirst().prefix(6))) { h in
                        Button { resumeHistory(h) } label: { HistoryRow(history: h) }
                    }
                }
            }
            HomeRecommendations()
            if !favorites.isEmpty {
                updates
                Section("最近收藏") {
                    ForEach(Array(favorites.prefix(5))) { f in
                        NavigationLink { AlbumScreen(album: f.toAlbum()) } label: {
                            FavoriteRow(favorite: f, history: historyForFavorite(f))
                        }
                    }
                }
            }
            Color.clear.frame(height: 64).listRowBackground(Color.clear)
        }
        .navigationTitle("听书")
        .task {
            if autoUpdates && !favorites.isEmpty && Date().timeIntervalSince1970-settings.double(forKey:"checked_at") > 21600 { await checkBooks() }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { showRanks = true } label: { Label("热播榜", systemImage: "flame") }
            }
        }
        .sheet(isPresented: $showRanks) { HotScreen().presentationDragIndicator(.visible) }
    }


    var body: some View {
        NavigationStack {
            if onDiscover != nil {
                home
            } else {
            VStack(spacing: 0) {
                // Tab + More menu
                HStack(spacing: 0) {
                    Picker("", selection: $selectedTab) {
                        Text("收藏 (\(favorites.count))").tag(0)
                        Text("历史 (\(histories.count))").tag(1)
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: .infinity)

                    // v1.4.3 · 需求 1：原导入页工具栏「+」Menu（B站/59听书导入入口）已删除
                    Menu {
                        Section("书籍排列") {
                            Button(action: { layout = 0 }) {
                                Label("列表", systemImage: layout == 0 ? "checkmark" : "list.bullet")
                            }
                            Button(action: { layout = 1 }) {
                                Label("九宫格", systemImage: layout == 1 ? "checkmark" : "square.grid.2x2")
                            }
                        }
                        Section("外部导入") {
                            Button(action: { showDocumentPicker = true }) {
                                Label("本地导入", systemImage: "folder")
                            }
                            Button(action: { showOnlineImport = true }) {
                                Label("网页导入", systemImage: "link")
                            }
                            Button(action: { showNetDiskInfo = true }) {
                                Label("网盘解析", systemImage: "cloud")
                                    .foregroundStyle(.secondary)
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .font(.title3)
                    }
                }
                .padding(.horizontal)
                .padding(.vertical, 8)

                // Content（build 48 · 需求 3：导入 tab 已删，仅剩收藏/历史两分支）
                if selectedTab == 0 {
                    shelfControls
                    if !removed.isEmpty {
                        Button("已移除收藏，点击撤销") {
                            let restore = removed
                            removed = []
                            Task { for book in restore { await container?.albumRepository.addFavorite(album:book) } }
                        }
                    }
                    favoritesContent
                } else {
                    historyContent
                }
            }
            // v2.0.0：去掉顶部大标题，内容整体上移
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .navigationBarTitleDisplayMode(.large)
            .alert("清空播放历史", isPresented: $showClearConfirm) {
                Button("清空", role: .destructive) { clearAllHistory() }
                Button("取消", role: .cancel) { }
            } message: {
                Text("将删除全部 \(histories.count) 条播放记录，且无法恢复。确定吗？")
            }
            .sheet(isPresented: $showOnlineImport) {
                OnlineImportSheet(
                    text: $onlineText,
                    onConfirm: {
                        parseOnlineImport(onlineText)
                        showOnlineImport = false
                    },
                    onDismiss: { showOnlineImport = false }
                )
            }
            .alert("网盘解析暂不可用", isPresented: $showNetDiskInfo) {
                Button("知道了") { }
            } message: {
                Text("百度、夸克、阿里等网盘的音频分享链接解析需登录态或开放平台凭据，App 端在未提供凭据前无法稳定获取直链；为避免引入 trust-all 等安全风险，本版本暂不提供该入口的实功能。")
            }
            .alert("导入", isPresented: $showImportMessage) {
                Button("知道了") { importMessage = nil }
            } message: {
                Text(importMessage ?? "")
            }
            .fileImporter(
                isPresented: $showDocumentPicker,
                allowedContentTypes: [UTType.audio, UTType.mpeg4Audio, UTType.mp3],
                allowsMultipleSelection: true
            ) { result in
                switch result {
                case .success(let urls):
                    processLocalImport(urls: urls)
                case .failure(let error):
                    importMessage = "选择文件失败: \(error.localizedDescription)"
                    showImportMessage = true
                }
            }
            // build 48 · 需求 3：navigationDestination(navToAlbum) 挂载随导入 tab
            // 一并移除——openImportedAlbum 导入页跳转链已无调用者。
            }
        }
        .alert("原章节已变更，请从目录重新选择", isPresented: $unavailable) {
            Button("知道了") {}
        }
    }

    /// build 28 · 按 (src, albumId) 查找最近一条播放历史，用于收藏卡片进度展示。
    private func historyForFavorite(_ f: FavoriteModel) -> HistoryModel? {
        histories.first { $0.src == f.src && $0.albumId == f.albumId }
    }

    @ViewBuilder
    private var favoritesContent: some View {
        if favorites.isEmpty {
            ContentUnavailableView("还没有收藏", systemImage: "books.vertical", description: Text("在发现页浏览并收藏书籍"))
        } else if layout == 0 {
            List {
                ForEach(visibleBooks) { f in cell(f, grid:false) }
                .onDelete(perform: deleteFavorites)
            }
            .listStyle(.plain)
        } else {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 100))], spacing: 12) {
                    ForEach(visibleBooks) { f in cell(f, grid:true) }
                }
                .padding(.horizontal)
            }
        }
    }

    @ViewBuilder
    private var historyContent: some View {
        if histories.isEmpty {
            ContentUnavailableView("暂无播放历史", systemImage: "clock", description: Text("开始收听吧"))
        } else {
            HStack {
                Spacer()
                Button(action: { showClearConfirm = true }) {
                    Image(systemName: "trash")
                        .foregroundStyle(.secondary)
                }
                .padding(.trailing)
            }
            if layout == 0 {
                List {
                    ForEach(histories) { h in
                        Button {
                            resumeHistory(h)
                        } label: {
                            HistoryRow(history: h)
                        }
                        .foregroundStyle(.primary)
                    }
                    .onDelete(perform: deleteHistories)
                }
                .listStyle(.plain)
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 100))], spacing: 12) {
                        ForEach(histories) { h in
                            Button {
                                resumeHistory(h)
                            } label: {
                                HistoryGridItem(history: h)
                            }
                        }
                    }
                    .padding(.horizontal)
                }
            }
        }
    }

    // build 48 · 需求 3：原「P0-4 导入书籍列表」（importedContent，含
    // 「暂无导入书籍」空态）随「导入」tab 一并删除；albumFromImported /
    // deleteImportedBooks 仅被其引用，同批移除。ImportedBookModel 数据层
    // 与外部导入 Menu 入口保留（本地导入/网页导入的写入链不受影响）。

    /// build 20 必修 2：书架恢复播放重建完整章节队列。
    /// 旧实现传 chapters: [chapter] 单章数组，恢复后上/下一章失效（播放队列只有一章）。
    /// 现改为：用历史里的 src/albumId/detailPath 拉取完整章节列表后入队；
    /// 拉取失败降级为旧的单章行为并打日志（不打断恢复）。
    private func resumeHistory(_ h: HistoryModel) {
        let request = UUID()
        resumeRequest = request
        let album = Album(
            albumId: h.albumId, title: h.albumTitle, author: nil, teller: nil,
            coverUrl: h.coverUrl, intro: nil, category: nil, categoryId: nil,
            type: nil, typeId: nil, status: nil, chapterCount: nil,
            updatedAt: nil, playCount: nil, available: true,
            source: h.src, detailPath: h.detailPath
        )
        let router = container?.sourceRouter
        let planner = HistoryResumePlanner(fetchChapters: { src, albumId, detailPath in
            guard let router else { throw HistoryResumePlanner.FetchUnavailableError() }
            return try await router.chapters(src: src, albumId: albumId, detailPath: detailPath)
        })
        Task { @MainActor in
            let outcome = await planner.plan(
                src: h.src, albumId: h.albumId, detailPath: h.detailPath,
                chapterIdx: h.chapterIdx, chapterTitle: h.chapterTitle
            )
            guard request == resumeRequest else { return }
            switch outcome {
            // build 54 · 需求 b / c（1 基源早一章缺陷修复）：
            // `HistoryResumePlanner.locate` 输出的是**数组位置（0 基）**，而旧实现传
            // `startIdx:` 会按「章 index 值」再匹配一次——1 基源（tingyou / 听友FM）
            // 上位置 k-1 命中章号 k-1，恢复稳定早一章（跨端续播在主力源上不可用）。
            // 现走 `startArrayPosition:` 直接按位置装载，不做二次猜测。
            case .fullQueue(let chapters, _):
                guard let startIdx = ListeningLibrary.verifiedPosition(in: chapters, index: h.chapterIdx, title: h.chapterTitle) else {
                    unavailable = true
                    return
                }
                container?.playbackManager.playQueue(
                    album: album, chapters: chapters,
                    startArrayPosition: startIdx, startPosMs: ListeningLibrary.resume(h.positionMs, since: h.updatedAt)
                )
            case .singleChapter(let chapter):
                let key = PlayUri.build(src: h.src, albumId: h.albumId, chapterIdx: h.chapterIdx)
                guard ChapterAudioCache.shared.cachedFileURL(forKey: key) != nil else {
                    unavailable = true
                    return
                }
                container?.playbackManager.playQueue(
                    album: album, chapters: [chapter],
                    startArrayPosition: 0, startPosMs: ListeningLibrary.resume(h.positionMs, since: h.updatedAt)
                )
            }
            onOpenPlayer()
        }
    }

    /// build 51 · P0-2（质检 NO-GO 必修）：三条删除路径原为直写 SwiftData，
    /// 现统一经 AlbumRepository 出口做本地删库（统一出口便于落库失败统一打印、
    /// 避免 UI 各自直写散落）。
    private func deleteFavorites(at offsets: IndexSet) {
        let list = visibleBooks
        let targets = offsets.compactMap { list.indices.contains($0) ? list[$0] : nil }
        removed = targets.map { $0.toAlbum() }
        guard let repo = container?.albumRepository else {
            // 无容器（预览 / 极端态）：退回本地删除，保证 UI 不卡住
            for f in targets { modelContext.delete(f) }
            do { try modelContext.save() } catch { print("deleteFavorites save failed: \(error)") }
            return
        }
        Task {
            for f in targets {
                await repo.deleteFavorite(src: f.src, albumId: f.albumId, detailPath: f.detailPath)
            }
        }
    }

    private func deleteHistories(at offsets: IndexSet) {
        for idx in offsets where histories.indices.contains(idx) {
            ListeningLibrary.shared.clear(histories[idx].toAlbum().listeningKey)
        }
        let targets = offsets.compactMap { histories.indices.contains($0) ? histories[$0] : nil }
        guard let repo = container?.albumRepository else {
            for idx in offsets where histories.indices.contains(idx) { modelContext.delete(histories[idx]) }
            do { try modelContext.save() } catch { print("deleteHistories save failed: \(error)") }
            return
        }
        Task {
            for h in targets {
                await repo.deleteHistory(src: h.src, albumId: h.albumId, detailPath: h.detailPath)
            }
        }
    }

    private func clearAllHistory() {
        ListeningLibrary.shared.clear()
        guard let repo = container?.albumRepository else {
            for h in histories { modelContext.delete(h) }
            do { try modelContext.save() } catch { print("clearAllHistory save failed: \(error)") }
            return
        }
        Task {
            // 清空 = 经统一仓储出口逐条删库
            _ = await repo.clearAllHistories()
        }
    }

    // MARK: - Local Import
    private func processLocalImport(urls: [URL]) {
        guard !urls.isEmpty else { return }
        let names = urls.map { $0.lastPathComponent }
        let sorted = names.enumerated().sorted {
            ImportOrganizer.naturalCompare($0.element, $1.element) < 0
        }
        let sortedNames = sorted.map { $0.element }
        let sortedUrls = sorted.map { urls[$0.offset] }
        let title = ImportOrganizer.suggestBookTitle(sortedNames)
        let links = sortedNames.enumerated().map { (idx, name) in
            ImportOrganizer.ImportLink(url: sortedUrls[idx].absoluteString, title: ImportOrganizer.chapterTitle(name))
        }
        Task {
            do {
                let _ = try await container?.importService.importLinks(
                    title: title,
                    links: links.map { ($0.url, $0.title) }
                )
                importMessage = "已导入《\(title)》（\(links.count) 集）"
                showImportMessage = true
            } catch {
                importMessage = "导入失败: \(error.localizedDescription)"
                showImportMessage = true
            }
        }
    }

    // MARK: - Online Import
    private func parseOnlineImport(_ text: String) {
        let result = ImportOrganizer.parseDirectLinks(text)
        if let bad = result.badLines, !bad.isEmpty {
            importMessage = "已拒绝非 https 链接：\(bad.prefix(2).joined(separator: "；"))"
            showImportMessage = true
            return
        }
        guard let links = result.links, !links.isEmpty else {
            importMessage = "未解析到有效链接"
            showImportMessage = true
            return
        }
        let title = ImportOrganizer.suggestBookTitle(links.map { $0.title ?? $0.url })
        Task {
            do {
                let _ = try await container?.importService.importLinks(
                    title: title,
                    links: links.map { ($0.url, $0.title) }
                )
                importMessage = "已导入《\(title)》（\(links.count) 条链接）"
                showImportMessage = true
            } catch {
                importMessage = "导入失败: \(error.localizedDescription)"
                showImportMessage = true
            }
        }
    }
}

// MARK: - Import Sheet

struct OnlineImportSheet: View {
    @Binding var text: String
    let onConfirm: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("一行一条 https 直链（可多行）。也支持一条 .m3u / .m3u8 播放列表链接。仅接受 https（App 禁明文流量）；不支持网盘分享页。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextEditor(text: $text)
                        .frame(minHeight: 120)
                }
            }
            .navigationTitle("在线导入")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消", action: onDismiss)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("解析", action: onConfirm)
                        .disabled(text.isEmpty)
                }
            }
        }
    }
}

struct HistoryRow: View {
    let history: HistoryModel
    var body: some View {
        HStack(spacing: 12) {
            CoverImage(url: history.coverUrl, size: 60, source: history.src)
            VStack(alignment: .leading, spacing: 4) {
                Text(history.albumTitle).lineLimit(1).font(.subheadline)
                Text("\(history.chapterTitle)").lineLimit(1).font(.caption).foregroundStyle(.secondary)
                Text(progressText).font(.caption2).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.vertical, 4)
    }

    var progressText: String {
        let pct = history.durationMs > 0 ? Int(Double(history.positionMs) / Double(history.durationMs) * 100) : 0
        return "\(history.chapterProgressText) · 本章已播 \(pct)%"
    }
}

struct HistoryGridItem: View {
    let history: HistoryModel
    var body: some View {
        VStack(spacing: 4) {
            CoverImage(url: history.coverUrl, size: 100, source: history.src)
            Text(history.albumTitle).lineLimit(1).font(.caption)
            Text("\(history.chapterTitle)").lineLimit(1).font(.caption2).foregroundStyle(.secondary)
        }
    }
}

private func completedText(_ favorite: FavoriteModel) -> String? {
    let key = favorite.toAlbum().listeningKey
    let total = max(favorite.chapterCount ?? 0, UserDefaults.standard.integer(forKey: "total_" + key))
    let count = ListeningLibrary.shared.completed(key).count
    guard count > 0 else { return nil }
    return total >= count ? "已听完 \(count)/\(total) 章" : "已听完 \(count) 章"
}

struct FavoriteRow: View {
    let favorite: FavoriteModel
    /// build 28 · 关联的播放历史（按 src+albumId 匹配），nil 表示未听过。
    let history: HistoryModel?

    var body: some View {
        HStack(spacing: 12) {
            CoverImage(url: favorite.coverUrl, size: 60, source: favorite.src)
            VStack(alignment: .leading, spacing: 4) {
                Text(favorite.title).lineLimit(1).font(.subheadline)
                if let author = favorite.author {
                    Text(author).lineLimit(1).font(.caption).foregroundStyle(.secondary)
                }
                // build 28 · 收藏进度：对齐 HistoryRow caption 风格
                Text(progressCaption).lineLimit(1).font(.caption2).foregroundStyle(.secondary)
                if let label = completedText(favorite) {
                    Text(label).font(.caption2).foregroundStyle(Color.accentColor)
                }
            }
            Spacer()
        }
        .padding(.vertical, 4)
    }

    private var progressCaption: String {
        guard let h = history else { return "未开始" }
        let pct = h.durationMs > 0 ? Int(Double(h.positionMs) / Double(h.durationMs) * 100) : 0
        return "\(h.chapterProgressText) · 本章已播 \(pct)%"
    }
}

struct FavoriteGridItem: View {
    let favorite: FavoriteModel
    /// build 28 · 关联的播放历史（按 src+albumId 匹配），nil 表示未听过。
    let history: HistoryModel?

    var body: some View {
        VStack(spacing: 4) {
            CoverImage(url: favorite.coverUrl, size: 100, source: favorite.src)
            Text(favorite.title).lineLimit(1).font(.caption)
            // build 28 · 收藏进度：网格中简化为百分比或「未开始」
            Text(progressCaption).lineLimit(1).font(.caption2).foregroundStyle(.secondary)
        }
    }

    private var progressCaption: String {
        guard let h = history else { return "未开始" }
        return completedText(favorite) ?? h.chapterProgressText
    }
}

// build 48 · 需求 3：原「Imported Book Views」（ImportedBookRow /
// ImportedBookGridItem，仅被导入 tab 的 importedContent 引用）随 tab 一并删除。
