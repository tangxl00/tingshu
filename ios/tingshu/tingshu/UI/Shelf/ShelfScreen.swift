import SwiftUI
import SwiftData
import Network

struct ShelfScreen: View {
    @Query(sort: \FavoriteModel.createdAt, order: .reverse) private var favorites: [FavoriteModel]
    @Query(sort: \HistoryModel.updatedAt, order: .reverse) private var histories: [HistoryModel]
    @Environment(\.appContainer) private var container
    @Environment(\.modelContext) private var modelContext

    @State private var managing = false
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
    private func finishManaging() {
        managing = false
        selectedBooks.removeAll()
    }

    private func organize(_ option: String, _ value: Any) {
        for key in selectedBooks { settings.set(value, forKey: option + "_" + key) }
        finishManaging()
        if option == "group" { groupFilter = ""; filter = "全部" }
        ListeningLibrary.shared.revision += 1
    }

    private func select(_ key: String) {
        managing = true
        if !selectedBooks.insert(key).inserted { selectedBooks.remove(key) }
    }

    private var groups: [String] {
        Set(favorites.compactMap { settings.string(forKey: "group_" + $0.toAlbum().listeningKey) }
            .filter { !$0.isEmpty }).sorted()
    }

    private var managementActions: some View {
        Menu("管理") {
            Button("新建分组") { groupName = ""; groupDialog = true }
            ForEach(groups, id: \.self) { name in Button(name) { organize("group", name) } }
            Button("移出分组") { organize("group", "") }
            Button("置顶") { organize("pin", true) }
            Button("取消置顶") { organize("pin", false) }
            Button("移除收藏", role: .destructive) {
                let books = visibleBooks
                let indices = books.indices.filter { selectedBooks.contains(books[$0].toAlbum().listeningKey) }
                finishManaging()
                deleteFavorites(at: IndexSet(indices))
            }
        }.disabled(selectedBooks.isEmpty)
    }

    @ViewBuilder
    private func cell(_ f: FavoriteModel) -> some View {
        let key = f.toAlbum().listeningKey
        let count = settings.integer(forKey: "new_" + key)
        let pinned = settings.bool(forKey: "pin_" + key)
        let item = FavoriteGridItem(favorite: f, history: historyForFavorite(f))
        if managing {
            Button { select(key) } label: {
                item.overlay(alignment: .topTrailing) {
                    Image(systemName: selectedBooks.contains(key) ? "checkmark.circle.fill" : "circle")
                        .font(.title3).foregroundStyle(Color.accentColor)
                        .background(.white, in: Circle()).padding(4)
                }
            }.accessibilityValue(selectedBooks.contains(key) ? "已选" : "未选")
        } else {
            NavigationLink { AlbumScreen(album: f.toAlbum()) } label: {
                item.overlay(alignment: .topLeading) {
                    if pinned || count > 0 {
                        HStack(spacing: 3) {
                            if pinned { Image(systemName: "pin.fill").accessibilityLabel("置顶") }
                            if count > 0 { Text("新增 \(count) 集").lineLimit(1) }
                        }
                        .font(.caption2.bold()).foregroundStyle(.white)
                        .padding(5).background(.black.opacity(0.68), in: RoundedRectangle(cornerRadius: 6))
                        .padding(4)
                    }
                }
            }.simultaneousGesture(LongPressGesture().onEnded { _ in select(key) })
        }
    }

    private var moreMenu: some View {
        Menu {
            Menu("分组与筛选") {
                ForEach(["全部", "待听", "在听", "已听完", "隐藏已听完", "追更"], id: \.self) { name in
                    Button {
                        filter = name
                        groupFilter = ""
                    } label: {
                        if groupFilter.isEmpty && filter == name { Label(name, systemImage: "checkmark") }
                        else { Text(name) }
                    }
                }
                if !groups.isEmpty {
                    Section("我的分组") {
                        ForEach(groups, id: \.self) { name in
                            Button { groupFilter = name } label: {
                                if groupFilter == name { Label(name, systemImage: "checkmark") }
                                else { Text(name) }
                            }
                        }
                    }
                }
            }
            Menu("排序") {
                Picker("排序", selection: $sort) {
                    ForEach(["添加时间", "最近收听", "书名"], id: \.self) { name in Text(name).tag(name) }
                }
            }
            Section("收藏追更") {
                Button(checking ? "检查中…" : "检查更新") { Task { await checkBooks() } }.disabled(checking)
                Toggle("启动时自动检查", isOn: $autoUpdates)
                Toggle("仅 Wi-Fi", isOn: $wifiOnly)
                Toggle("缓存新章（每本最多 5 章）", isOn: $cacheUpdates)
            }
        } label: { Label("更多", systemImage: "ellipsis") }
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
    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if !updateText.isEmpty { Text(updateText).font(.caption).foregroundStyle(.secondary) }
                if !removed.isEmpty {
                    Button("已移除收藏，点击撤销") {
                        let restore = removed
                        removed = []
                        Task { for book in restore { await container?.albumRepository.addFavorite(album: book) } }
                    }
                    .padding(.bottom, 6)
                }
                favoritesContent
            }
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Text(managing ? "已选 \(selectedBooks.count) 本" : "书架")
                        .font(.title2.bold()).accessibilityAddTraits(.isHeader)
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if managing {
                        managementActions
                        Button("取消") { finishManaging() }
                    } else {
                        Button("管理") { managing = true }.disabled(favorites.isEmpty)
                        moreMenu
                    }
                }
            }
            .task {
                if autoUpdates && !favorites.isEmpty && Date().timeIntervalSince1970 - settings.double(forKey: "checked_at") > 21600 {
                    await checkBooks()
                }
            }
            .alert("新建分组", isPresented: $groupDialog) {
                TextField("分组名称", text: $groupName)
                Button("移入") { organize("group", String(groupName.trimmingCharacters(in: .whitespaces).prefix(16))) }
                    .disabled(groupName.trimmingCharacters(in: .whitespaces).isEmpty)
                Button("取消", role: .cancel) {}
            }
        }
    }

    /// build 28 · 按 (src, albumId) 查找最近一条播放历史，用于收藏卡片进度展示。
    private func historyForFavorite(_ f: FavoriteModel) -> HistoryModel? {
        histories.first { $0.src == f.src && $0.albumId == f.albumId }
    }

    @ViewBuilder
    private var favoritesContent: some View {
        let books = visibleBooks
        if favorites.isEmpty {
            ContentUnavailableView("还没有收藏", systemImage: "books.vertical", description: Text("在发现页浏览并收藏书籍"))
        } else if books.isEmpty {
            ContentUnavailableView("此分类暂无书籍", systemImage: "books.vertical")
        } else {
            ScrollView {
                BookGrid {
                    ForEach(books) { f in cell(f) }
                }.padding(.horizontal).padding(.top, 8).padding(.bottom, 84)
            }
        }
    }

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

}

private func completedText(_ favorite: FavoriteModel) -> String? {
    let key = favorite.toAlbum().listeningKey
    let total = max(favorite.chapterCount ?? 0, UserDefaults.standard.integer(forKey: "total_" + key))
    let count = ListeningLibrary.shared.completed(key).count
    guard count > 0 else { return nil }
    return total >= count ? "已听完 \(count)/\(total) 章" : "已听完 \(count) 章"
}

struct FavoriteGridItem: View {
    let favorite: FavoriteModel
    /// build 28 · 关联的播放历史（按 src+albumId 匹配），nil 表示未听过。
    let history: HistoryModel?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Color.clear.aspectRatio(1, contentMode: .fit).overlay {
                GeometryReader { geo in CoverImage(url: favorite.coverUrl, size: geo.size.width, source: favorite.src) }
            }
            Text(favorite.title).lineLimit(2).font(.subheadline.weight(.semibold))
            // build 28 · 收藏进度：网格中简化为百分比或「未开始」
            Text(progressCaption).lineLimit(1).font(.caption).foregroundStyle(.secondary)
        }
    }

    private var progressCaption: String {
        guard let h = history else { return "未开始" }
        return completedText(favorite) ?? h.chapterProgressText
    }
}
