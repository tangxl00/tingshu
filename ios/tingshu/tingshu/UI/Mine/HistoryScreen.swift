import SwiftUI
import SwiftData

/// 「我的 → 常用 → 听书历史」使用原播放记录，保留整本续听和单条移除。
struct HistoryScreen: View {
    @Query(filter: HistoryModel.visibleHistory, sort: \HistoryModel.updatedAt, order: .reverse)
    private var histories: [HistoryModel]
    @Environment(\.appContainer) private var container
    @Environment(\.modelContext) private var modelContext
    @Environment(\.openPlayer) private var onOpenPlayer
    @State private var showClearConfirm = false
    @State private var clearFailed = false
    @State private var unavailable = false
    @State private var resumeRequest = UUID()

    var body: some View {
        Group {
            if histories.isEmpty {
                ContentUnavailableView("暂无播放历史", systemImage: "clock", description: Text("开始收听吧"))
            } else {
                ScrollView {
                    BookGrid {
                        ForEach(histories) { h in
                            Button { resumeHistory(h) } label: { HistoryGridItem(history: h) }
                                .contextMenu {
                                    Button("移除历史", role: .destructive) {
                                        if let index = histories.firstIndex(where: { $0.id == h.id }) {
                                            deleteHistories(at: IndexSet(integer: index))
                                        }
                                    }
                                }
                        }
                    }.padding(.horizontal).padding(.top, 8).padding(.bottom, 84)
                }
            }
        }
        .navigationTitle("听书历史")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("清空", role: .destructive) { showClearConfirm = true }
                    .disabled(histories.isEmpty)
            }
        }
        .alert("清空播放历史", isPresented: $showClearConfirm) {
            Button("清空", role: .destructive) { clearAllHistory() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("清空后，书架内书籍的播放进度和已听标记会保留，未加入书架的书籍将失去这些信息。")
        }
        .alert("未能清空听书历史，请重试", isPresented: $clearFailed) {
            Button("知道了") {}
        }
        .alert("原章节已变更，请从目录重新选择", isPresented: $unavailable) {
            Button("知道了") {}
        }
        .onDisappear { resumeRequest = UUID() }
    }

    /// build 20 必修 2：历史恢复播放重建完整章节队列。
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

    private func deleteHistories(at offsets: IndexSet) {
        resumeRequest = UUID()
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
        resumeRequest = UUID()
        let repo = container?.albumRepository ?? AlbumRepository(apiClient: APIClient(), modelContext: modelContext)
        Task {
            do { try await repo.clearAllHistories() }
            catch { clearFailed = true }
        }
    }
}

struct HistoryGridItem: View {
    let history: HistoryModel
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Color.clear.aspectRatio(1, contentMode: .fit).overlay {
                GeometryReader { geo in CoverImage(url: history.coverUrl, size: geo.size.width, source: history.src) }
            }
            Text(history.albumTitle).lineLimit(2).font(.subheadline.weight(.semibold))
            Text(history.chapterTitle).lineLimit(1).font(.caption).foregroundStyle(.secondary)
            Text(history.chapterProgressText).lineLimit(1).font(.caption).foregroundStyle(.secondary)
        }
    }
}
