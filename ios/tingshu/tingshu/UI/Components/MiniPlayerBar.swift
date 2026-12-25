import SwiftUI

/**
 * 吸底迷你播放条（对应 Android MiniPlayerBar）。
 * - 无播放会话时整体隐藏、不占位
 * - 封面 + 书名 + 章节名 + 播放/暂停按钮
 * - 点击条身进入播放器页（同队列续播）
 * - 播放/暂停按钮只切换播放、不跳转
 */
struct MiniPlayerBar: View {
    @Environment(\.appContainer) private var container
    let onTap: () -> Void

    private var pm: PlaybackManager? { container?.playbackManager }
    private var hasMedia: Bool {
        guard let pm = pm else { return false }
        return !pm.currentAlbumTitle.isEmpty
    }

    var body: some View {
        Group {
            if hasMedia {
                HStack(spacing: 10) {
                    // Cover (tap -> player)
                    Button(action: onTap) {
                        CoverImage(url: pm?.coverUrl, size: 40, source: pm?.currentAlbum?.source)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(.plain)

                    // Title + chapter (tap -> player)
                    Button(action: onTap) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(pm?.currentAlbumTitle.isEmpty == false ? pm!.currentAlbumTitle : "正在播放")
                                .font(.subheadline)
                                .lineLimit(1)
                            if let pm, pm.durationMs > 0 {
                                ProgressView(value: max(0, min(1, Double(pm.currentPositionMs)/Double(pm.durationMs))))
                            }
                            Text(pm?.currentChapterTitle.isEmpty == false ? pm!.currentChapterTitle : "")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .buttonStyle(.plain)

                    Spacer()

                    // Play/Pause button
                    Button(action: {
                        if pm?.playbackError != nil { pm?.retryCurrentChapter() } else { pm?.togglePlayPause() }
                    }) {
                        Image(systemName: pm?.playbackError != nil ? "arrow.clockwise" : (pm?.isPlaying ?? false) ? "pause.fill" : "play.fill")
                            .font(.title3)
                            .foregroundStyle(.white)
                            .frame(width: 40, height: 40)
                            .background(Color.accentColor)
                            .clipShape(Circle())
                    }
                    .buttonStyle(.plain)
                    // build 45.2 · CI 第二轮（反馈 2 修复）：mini 播放/暂停按钮
                    // 补无障碍锚（与 PlayerScreen 同口径）——此前纯 SF Symbol
                    // 无文本，XCUITest「暂停」判据看不见 mini 栏的播放态
                    //（用例 H 的判据锚错面：点集后 App 停在详情页 + MiniPlayerBar）。
                    // 顺带是 VoiceOver 正确行为。
                    .accessibilityLabel((pm?.isPlaying ?? false) ? "暂停" : "播放")
                    .accessibilityIdentifier("mini_play_pause")
                    Button { pm?.nextChapter() } label: { Image(systemName: "forward.end.fill").frame(width: 44, height: 44) }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .simultaneousGesture(DragGesture().onEnded { if $0.translation.height < -24 { onTap() } })
                .contextMenu {
                    if let album = pm?.currentAlbum, let repo = container?.albumRepository {
                        Button("加入收藏", systemImage: "heart") {
                            Task {
                                if !(await repo.isFavorite(src: album.source, albumId: album.albumId)) {
                                    await repo.addFavorite(album: album)
                                }
                            }
                        }
                    }
                    Button("听完本章") { pm?.applySleepTimer(config: SleepTimerConfig(mode: .endOfChapter)) }
                    Button("30 分钟") { pm?.applySleepTimer(config: SleepTimerConfig(mode: .countdown, minutes: 30)) }
                    ForEach([Float(1),1.25,1.5,1.75,2], id: \.self) { s in
                        Button(ListeningLibrary.rate(s)) { pm?.speed = s }
                    }
                }
                .background(.ultraThinMaterial)
                .clipShape(RoundedRectangle(cornerRadius: 16))
                .shadow(radius: 4)
                .padding(.horizontal, 12)
            }
        }
    }
}
