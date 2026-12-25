import SwiftUI

struct SleepReadout: View {
    let pm: PlaybackManager
    var body: some View {
        if pm.sleepConfig.mode == .endOfChapter {
            Text("剩 \(pm.sleepConfig.chapters) 章")
        } else if pm.sleepConfig.mode != .off, let date = pm.sleepDeadline {
            Text(date, style: .timer).monospacedDigit().frame(maxWidth: 78)
        } else { Text("定时") }
    }
}

struct EditionPicker: View {
    let pm: PlaybackManager
    @Environment(\.appContainer) private var container
    @Environment(\.dismiss) private var dismiss
    @State private var books: [Album] = []
    @State private var chosen: Album?
    @State private var chapters: [Chapter] = []
    @State private var selected = 0
    @State private var message = "正在查找同名版本…"
    @State private var busy = false
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 12) {
                Text("原章节 · \(pm.currentChapterTitle)")
                if let book = chosen, chapters.indices.contains(selected) {
                    Text("\(book.title) · \(book.teller ?? "主播未知")")
                    Text("建议第 \(selected+1) 章 · \(chapters[selected].title)")
                    Button("从章首开始") { play(book, offset: 0) }
                    if chapters[selected].title == pm.currentChapterTitle {
                        Button("沿用原时间点（不同录制可能有偏差）") { play(book, offset: pm.currentPositionMs) }
                    }
                    Button("返回其他版本") { chosen = nil }
                    Text("手动选章").font(.headline)
                    ChapterGrid {
                        ForEach(chapters.indices, id: \.self) { n in
                            Button { selected = n } label: {
                                Text(chapters[n].title).lineLimit(2, reservesSpace: true)
                                    .frame(maxWidth: .infinity, alignment: .leading).padding(8)
                                    .background(n == selected ? Color.accentColor.opacity(0.12) : Color(.secondarySystemBackground),
                                                in: RoundedRectangle(cornerRadius: 10))
                            }
                        }
                    }
                } else {
                    if !message.isEmpty { Text(message).foregroundStyle(.secondary) }
                    BookGrid {
                        ForEach(books, id: \.listeningKey) { b in
                            Button { Task { await select(b) } } label: { BookTile(book: b, showSource: true) }
                                .buttonStyle(.plain).disabled(busy)
                        }
                    }
                }
                }.padding()
            }
            .navigationTitle("换源续听")
            .toolbar { Button("关闭") { dismiss() } }
            .task {
                guard let container, let album = pm.currentAlbum else { return }
                let searcher = AggregateSearcher(searcher: container.sourceRouter, enabledStore: container.sourceEnabledStore)
                let result = await searcher.search(keyword: album.title)
                books = result.albums.filter { $0.source != album.source && $0.title.contains(album.title) }
                message = books.isEmpty ? "没有可用的同名版本" : "核对主播和章节后再切换"
            }
        }
    }
    private func select(_ b: Album) async {
        guard let container else { return }
        busy = true
        defer { busy = false }
        message = "正在核对章节…"
        guard let list = try? await container.sourceRouter.chapters(src: b.source, albumId: b.albumId, detailPath: b.detailPath), !list.isEmpty else {
            message = "目录暂不可用，请选择其他版本"
            return
        }
        chapters = list
        selected = list.firstIndex { $0.title == pm.currentChapterTitle } ?? min(pm.currentChapterIdx,list.count - 1)
        chosen = b
        message = ""
    }
    private func play(_ book: Album, offset: Int64) {
        pm.playQueue(album: book, chapters: chapters, startArrayPosition: selected, startPosMs: offset)
        dismiss()
    }
}
