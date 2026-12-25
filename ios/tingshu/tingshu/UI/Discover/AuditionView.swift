import SwiftUI
import AVFoundation

struct BookGrid<Content: View>: View {
    @Environment(\.horizontalSizeClass) private var width
    @Environment(\.dynamicTypeSize) private var type
    @ViewBuilder let content: () -> Content

    var body: some View {
        let count = type.isAccessibilitySize ? 2 : (width == .regular ? 5 : 3)
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top),
                                 count: count), spacing: 16) {
            content()
        }.buttonStyle(.plain)
    }
}

struct BookTile: View {
    let book: Album
    var showSource = false
    var rank: Int? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Color.clear.aspectRatio(1, contentMode: .fit).overlay {
                GeometryReader { geo in
                    CoverImage(url: book.coverUrl, size: geo.size.width, source: book.source)
                }
            }
            .overlay(alignment: .topLeading) {
                if let rank {
                    Text("\(rank)").font(.caption.bold()).foregroundStyle(.white)
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(rank <= 3 ? Color.orange : Color.black.opacity(0.65), in: Capsule())
                        .padding(4)
                }
            }
            Text(book.title).font(.subheadline.weight(.semibold)).lineLimit(2)
            HStack(spacing: 3) {
                Text(book.teller ?? book.author ?? SourceRegistry.displayName(src: book.source))
                    .lineLimit(1)
                if let count = book.chapterCount {
                    Text("· \(count)集").lineLimit(1).layoutPriority(1)
                }
            }.font(.caption).foregroundStyle(.secondary)
            if showSource || book.status == 0 || (book.source == SourceRegistry.YTYSXS && (book.playCount ?? 0) > 0) {
                HStack(spacing: 4) {
                    if showSource {
                        Text(SourceRegistry.displayName(src: book.source))
                            .foregroundStyle(Color.accentColor).layoutPriority(1)
                    }
                    if book.status == 0 { Text("完结") }
                    if book.source == SourceRegistry.YTYSXS, let plays = book.playCount, plays > 0 {
                        Text("\(plays)次")
                    }
                }.font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
        }.contentShape(Rectangle())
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
