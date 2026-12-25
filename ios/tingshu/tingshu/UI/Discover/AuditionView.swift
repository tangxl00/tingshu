import SwiftUI
import AVFoundation

struct BookTile: View {
    let book: Album
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Color.clear.aspectRatio(1, contentMode: .fit).overlay {
                GeometryReader { geo in
                    CoverImage(url: book.coverUrl, size: geo.size.width, source: book.source)
                }
            }
            Text(book.title).font(.subheadline.weight(.medium)).lineLimit(2, reservesSpace: true)
            Text(book.teller ?? book.author ?? SourceRegistry.displayName(src: book.source))
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
    }
}

struct HomeRecommendations: View {
    @Environment(\.appContainer) private var container
    @State private var model = DiscoverViewModel()
    @State private var offset = 0
    var body: some View {
        Section {
            if !model.albums.isEmpty {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(0..<min(model.albums.count, 3), id: \.self) { n in
                        let book = model.albums[(offset + n) % model.albums.count]
                        NavigationLink { AlbumScreen(album: book) } label: { BookTile(book: book) }
                            .buttonStyle(.plain)
                    }
                }
            } else if model.loadError != nil {
                Button("重新加载推荐") { Task { await model.loadRank(section: "recommend") } }
            } else { ProgressView() }
        } header: {
            HStack {
                Text("热门推荐")
                Spacer()
                if model.albums.count > 3 {
                    Button("换一批") { offset = (offset + 3) % model.albums.count }
                }
            }
        }.task {
            guard let container, model.albums.isEmpty,
                  ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
            model.attach(apiClient: container.apiClient, sourceRouter: container.sourceRouter)
            await model.loadRank(section: "recommend")
        }
    }
}

/// 试听与主播放器隔离。关闭、切入后台、开始正片或播放完毕时释放试听条目。
struct AuditionView: View {
    let book: Album
    @Environment(\.appContainer) private var container
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var player = AVPlayer()
    @State private var message = "正在加载试听…"
    @State private var attempt = UUID()
    @State private var ended = false
    var body: some View {
        VStack(spacing: 16) {
            Text(book.title).font(.headline).lineLimit(2)
            Text(book.teller ?? SourceRegistry.displayName(src: book.source))
            Text(message).monospacedDigit()
            if ended { Button("重新试听") { attempt = UUID() } }
            Button("关闭试听") { dismiss() }.buttonStyle(.borderedProminent)
        }.padding()
        .task(id: attempt) { await audition() }
        .onChange(of: phase) { _, state in if state == .background { stop(); dismiss() } }
        .onChange(of: container?.playbackManager.isPlaying) { _, playing in
            if playing == true { stop(); dismiss() }
        }
        .onDisappear { stop() }
    }
    private func stop() {
        player.pause()
        player.replaceCurrentItem(with: nil)
    }
    @MainActor private func audition() async {
        guard let container else { return }
        ended = false
        message = "正在加载试听…"
        do {
            let router = container.sourceRouter
            let list = try await router.chapters(src: book.source, albumId: book.albumId, detailPath: book.detailPath)
            guard let first = list.first else { throw URLError(.resourceUnavailable) }
            let raw = try await router.playUrl(src: book.source, albumId: book.albumId, chapterIdx: first.index, detailPath: book.detailPath)
            try Task.checkCancellation()
            guard let url = URL(string: raw), ["https", "http"].contains(url.scheme ?? "") else { throw URLError(.badURL) }
            var request = URLRequest(url: url)
            PlaybackManager.applyBiliCdnHeaders(to: &request, url: url)
            let asset = AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": request.allHTTPHeaderFields ?? [:]])
            let item = AVPlayerItem(asset: asset)
            item.forwardPlaybackEndTime = CMTime(seconds: 30, preferredTimescale: 600)
            if container.playbackManager.isPlaying { container.playbackManager.pause() }
            player.replaceCurrentItem(with: item)
            player.play()
            let start = Date()
            while player.currentItem === item {
                try await Task.sleep(for: .milliseconds(200))
                if item.status == .failed || Date().timeIntervalSince(start) > 55 { throw URLError(.timedOut) }
                let seconds = item.currentTime().seconds
                if seconds.isFinite, seconds >= 0 {
                    message = "试听 · \(min(30, Int(seconds))) / 30 秒"
                    if seconds >= 30 || (seconds > 0 && player.timeControlStatus == .paused) { break }
                }
            }
            message = "试听结束"
        } catch {
            if Task.isCancelled { return }
            message = "当前版本暂时无法试听"
        }
        stop()
        ended = true
    }
}
