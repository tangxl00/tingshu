import SwiftUI

struct ListeningActions: View {
    let pm: PlaybackManager
    @Binding var night: Bool
    @Binding var alternatives: Bool
    var body: some View {
        HStack(spacing: 16) {
            Button("睡前", systemImage: "moon.stars") { night = true }
            Menu {
                let queue = ListeningLibrary.shared.queue
                if queue.isEmpty { Text("请在书籍详情页加入下一本书") }
                ForEach(queue, id: \.listeningKey) { book in
                    Button("移除 · \(book.title)", role: .destructive) {
                        ListeningLibrary.shared.queue.removeAll { $0.listeningKey == book.listeningKey }
                    }
                }
            } label: { Label("队列 \(ListeningLibrary.shared.queue.count)", systemImage: "text.line.first.and.arrowtriangle.forward") }
            Button("换源", systemImage: "arrow.left.arrow.right") { alternatives = true }
        }.font(.subheadline)
    }
}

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

struct BedtimeView: View {
    let pm: PlaybackManager
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            ScrollView {
                VStack(spacing: 24) {
                    Button("退出睡前模式") { dismiss() }
                    CoverImage(url: pm.coverUrl, size: 140, source: pm.currentAlbum?.source).opacity(0.32)
                    Text(pm.currentAlbumTitle).foregroundStyle(.secondary)
                    Text(pm.currentChapterTitle).font(.title2.bold()).multilineTextAlignment(.center)
                    Button { pm.togglePlayPause() } label: {
                        Image(systemName: pm.isPlaying ? "pause.circle.fill" : "play.circle.fill").font(.system(size: 100))
                    }
                    SleepReadout(pm: pm)
                    HStack(spacing: 18) {
                        ForEach(1...3, id: \.self) { n in
                            Button("\(n) 章") { pm.applySleepTimer(config: SleepTimerConfig(mode: .endOfChapter, chapters: n)) }
                        }
                        Button("30 分钟") { pm.applySleepTimer(config: SleepTimerConfig(mode: .countdown, minutes: 30)) }
                        Button("关闭") { pm.applySleepTimer(config: SleepTimerConfig()) }
                    }
                    if let key = pm.currentAlbum?.listeningKey, key == UserDefaults.standard.string(forKey: "sleep_album"),
                       let data = UserDefaults.standard.data(forKey: "sleep_mark"),
                       let point = try? JSONDecoder().decode(ListeningMark.self, from: data) {
                        Button("回到睡前 · \(point.title)") {
                            pm.applySleepTimer(config: SleepTimerConfig())
                            pm.playBookmark(point)
                        }
                    }
                }.padding(24).foregroundStyle(Color.white.opacity(0.65))
            }
        }.preferredColorScheme(.dark)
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
            List {
                Text("原章节 · \(pm.currentChapterTitle)")
                if let book = chosen, chapters.indices.contains(selected) {
                    Text("\(book.title) · \(book.teller ?? "主播未知")")
                    Text("建议第 \(selected+1) 章 · \(chapters[selected].title)")
                    Button("从章首开始") { play(book, offset: 0) }
                    if chapters[selected].title == pm.currentChapterTitle {
                        Button("沿用原时间点（不同录制可能有偏差）") { play(book, offset: pm.currentPositionMs) }
                    }
                    Button("返回其他版本") { chosen = nil }
                    Section("手动选章") {
                        ForEach(chapters.indices, id: \.self) { n in
                            Button(chapters[n].title) { selected = n }
                        }
                    }
                } else {
                    if !message.isEmpty { Text(message).foregroundStyle(.secondary) }
                    ForEach(books, id: \.listeningKey) { b in
                        Button { Task { await select(b) } } label: { AlbumRow(album: b) }.disabled(busy)
                    }
                }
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
