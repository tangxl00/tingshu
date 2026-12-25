import SwiftUI
import SwiftData
import Network

struct ShelfScreen: View {
    @Query(sort: \FavoriteModel.createdAt, order: .reverse) private var favorites: [FavoriteModel]
    @Query(sort: \HistoryModel.updatedAt, order: .reverse) private var histories: [HistoryModel]
    @Environment(\.appContainer) private var container
    @AppStorage("shelf_grid") private var grid = true
    @AppStorage("shelf_by_name") private var byName = false
    @State private var showManagement = false
    @State private var openedBook: Album?
    @State private var selectedBooks = Set<String>()
    @State private var confirmRemoval = false
    @State private var removed: [RemovedFavorite] = []
    @State private var saving = false
    @State private var saveError = false
    @State private var checking = false
    @State private var updateText = ""
    @AppStorage("auto_updates") private var autoUpdates = false
    @AppStorage("wifi_only") private var wifiOnly = true
    @AppStorage("cache_updates") private var cacheUpdates = false
    @Environment(\.dynamicTypeSize) private var dynamicType
    private let settings = UserDefaults.standard

    private var selecting: Bool { !selectedBooks.isEmpty }
    private var visibleBooks: [FavoriteModel] {
        guard byName else { return favorites }
        return favorites.sorted { first, second in
            let order = first.title.localizedStandardCompare(second.title)
            if order == .orderedSame { return first.createdAt > second.createdAt }
            return order == .orderedAscending
        }
    }

    private var management: some View {
        VStack(spacing: 18) {
            Text("管理").font(.headline)
            preference("书架排列", first: "列表", second: "宫格", selection: $grid)
            Divider()
            preference("书籍排序", first: "时间", second: "名字", selection: $byName)
        }
        .padding(.horizontal, 22).padding(.vertical, 24)
        .presentationDetents(dynamicType.isAccessibilitySize ? [.medium, .large] : [.height(206)])
        .presentationDragIndicator(.visible)
    }

    private func preference(_ title: String, first: String, second: String, selection: Binding<Bool>) -> some View {
        let layout = dynamicType.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
            : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            Text(title).font(.body.weight(.semibold)).frame(maxWidth: .infinity, alignment: .leading)
            Picker(title, selection: selection) {
                Text(first).tag(false)
                Text(second).tag(true)
            }
            .labelsHidden().pickerStyle(.segmented)
            .frame(maxWidth: dynamicType.isAccessibilitySize ? .infinity : 200)
        }
    }

    private func clearSelection() {
        selectedBooks.removeAll()
    }

    private func toggleSelection(_ key: String) {
        if !selectedBooks.insert(key).inserted { selectedBooks.remove(key) }
    }

    private func activate(_ book: FavoriteModel) {
        if selecting { toggleSelection(book.toAlbum().listeningKey) }
        else { openedBook = book.toAlbum() }
    }

    private func cell(_ book: FavoriteModel, history: HistoryModel?) -> some View {
        let key = book.toAlbum().listeningKey
        let checked = selectedBooks.contains(key)
        let count = settings.integer(forKey: "new_" + key)
        let gesture = LongPressGesture(minimumDuration: 0.45)
            .exclusively(before: TapGesture())
            .onEnded { result in
                switch result {
                case .first: toggleSelection(key)
                case .second: activate(book)
                }
            }
        return FavoriteItem(favorite: book, history: history, grid: grid, selecting: selecting,
                            checked: checked, newCount: count)
            .contentShape(Rectangle())
            .gesture(gesture)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityValue(selecting ? (checked ? "已选" : "未选") : "")
            .accessibilityAction { activate(book) }
            .accessibilityAction(named: "选择书籍") { toggleSelection(key) }
            .accessibilityIdentifier("shelf_book_" + key)
    }

    private var moreMenu: some View {
        Menu {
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
                if !selecting {
                    if !updateText.isEmpty { Text(updateText).font(.caption).foregroundStyle(.secondary) }
                    if !removed.isEmpty {
                        Button("已从书架删除 \(removed.count) 本，点击撤销") {
                            Task { await undoRemoval() }
                        }.padding(.bottom, 6)
                    }
                }
                favoritesContent
            }
            .disabled(saving)
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(item: $openedBook) { AlbumScreen(album: $0) }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Text(selecting ? "已选 \(selectedBooks.count) 本" : "书架")
                        .font(.title2.bold()).accessibilityAddTraits(.isHeader)
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if selecting {
                        Button("取消") { clearSelection() }
                        Button("删除", role: .destructive) { confirmRemoval = true }.tint(.red)
                    } else {
                        Button("管理") { showManagement = true }
                        moreMenu
                    }
                }
            }
            .sheet(isPresented: $showManagement) { management }
            .alert("从书架删除 \(selectedBooks.count) 本书？", isPresented: $confirmRemoval) {
                Button("取消", role: .cancel) {}
                Button("删除", role: .destructive) {
                    let keys = selectedBooks
                    clearSelection()
                    Task { await deleteFavorites(keys) }
                }
            } message: { Text("仅移除收藏，保留收听历史。") }
            .alert("书架保存失败，请重试", isPresented: $saveError) { Button("知道了") {} }
            .onChange(of: favorites.map { $0.toAlbum().listeningKey }) { _, keys in
                selectedBooks.formIntersection(keys)
                if selectedBooks.isEmpty { confirmRemoval = false }
            }
            .onDisappear { clearSelection() }
            .task {
                if autoUpdates && !favorites.isEmpty && Date().timeIntervalSince1970 - settings.double(forKey: "checked_at") > 21600 {
                    await checkBooks()
                }
            }
        }
    }

    @ViewBuilder
    private var favoritesContent: some View {
        let books = visibleBooks
        let _ = ListeningLibrary.shared.revision
        let lookup = Dictionary(histories.map { ($0.toAlbum().listeningKey, $0) }, uniquingKeysWith: { a, _ in a })
        if books.isEmpty {
            ContentUnavailableView("还没有收藏", systemImage: "books.vertical", description: Text("在发现页浏览并收藏书籍"))
        } else {
            GeometryReader { geometry in
                ScrollView {
                    Group {
                        if grid {
                            BookGrid {
                                ForEach(books) { book in
                                    cell(book, history: lookup[book.toAlbum().listeningKey])
                                }
                            }
                        } else {
                            LazyVStack(spacing: 0) {
                                ForEach(books) { book in
                                    cell(book, history: lookup[book.toAlbum().listeningKey])
                                    Divider().padding(.leading, 78)
                                }
                            }
                        }
                    }
                    .padding(.horizontal).padding(.top, 8).padding(.bottom, 84)
                    .frame(maxWidth: .infinity, minHeight: geometry.size.height, alignment: .top)
                    .background {
                        // 只有书籍之外的空白接收取消手势，滚动和点击书籍不会触发。
                        if selecting {
                            Color.clear.contentShape(Rectangle())
                                .onTapGesture { clearSelection() }
                                .accessibilityHidden(true)
                        }
                    }
                }
            }
        }
    }

    @MainActor private func deleteFavorites(_ keys: Set<String>) async {
        guard !keys.isEmpty, !saving, let repo = container?.albumRepository else { return }
        saving = true
        defer { saving = false }
        do { removed = try await repo.deleteFavorites(keys: keys) }
        catch { saveError = true }
    }

    @MainActor private func undoRemoval() async {
        guard !removed.isEmpty, !saving, let repo = container?.albumRepository else { return }
        saving = true
        defer { saving = false }
        do {
            try await repo.restoreFavorites(removed)
            removed = []
        } catch { saveError = true }
    }
}

private func completedText(_ favorite: FavoriteModel) -> String? {
    let key = favorite.toAlbum().listeningKey
    let total = max(favorite.chapterCount ?? 0, UserDefaults.standard.integer(forKey: "total_" + key))
    let count = ListeningLibrary.shared.completed(key).count
    guard count > 0 else { return nil }
    return total >= count ? "已听完 \(count)/\(total) 章" : "已听完 \(count) 章"
}

private struct FavoriteItem: View {
    let favorite: FavoriteModel
    let history: HistoryModel?
    let grid: Bool
    let selecting: Bool
    let checked: Bool
    let newCount: Int

    var body: some View {
        if grid {
            VStack(alignment: .leading, spacing: 4) {
                Color.clear.aspectRatio(1, contentMode: .fit).overlay {
                    GeometryReader { geo in CoverImage(url: favorite.coverUrl, size: geo.size.width, source: favorite.src) }
                }
                .overlay(alignment: .topTrailing) {
                    if selecting { indicator.padding(5) }
                    else if newCount > 0 {
                        Text("新增 \(newCount) 集").font(.caption2.bold()).foregroundStyle(.white)
                            .padding(5).background(.black.opacity(0.68), in: RoundedRectangle(cornerRadius: 6))
                            .padding(4)
                    }
                }
                Text(favorite.title).lineLimit(2).font(.subheadline.weight(.semibold))
                Text(progressCaption).lineLimit(1).font(.caption).foregroundStyle(.secondary)
            }
        } else {
            HStack(spacing: 14) {
                CoverImage(url: favorite.coverUrl, size: 64, source: favorite.src)
                VStack(alignment: .leading, spacing: 6) {
                    Text(favorite.title).lineLimit(2).font(.body.weight(.semibold))
                    Text(progressCaption).lineLimit(1).font(.subheadline).foregroundStyle(.secondary)
                    if newCount > 0 { Text("新增 \(newCount) 集").font(.caption).foregroundStyle(Color.accentColor) }
                }
                Spacer(minLength: 0)
                if selecting { indicator }
                else { Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary) }
            }.padding(.vertical, 8)
        }
    }

    private var indicator: some View {
        Image(systemName: checked ? "checkmark.circle.fill" : "circle")
            .font(.title3).foregroundStyle(Color.accentColor).background(.white, in: Circle())
    }

    private var progressCaption: String {
        guard let history else { return "未开始" }
        return completedText(favorite) ?? history.chapterProgressText
    }
}
