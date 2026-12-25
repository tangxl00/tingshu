import SwiftUI
import UIKit

struct PlayerScreen: View {
    @Environment(\.appContainer) private var container
    @Environment(\.dismiss) private var dismiss

    /// build 23：弹窗呈现机制重构——四个 `.sheet(isPresented:)` 挂在同一视图链上是
    /// SwiftUI 已知限制（只有最后挂载的可靠生效），真机表现为倍速/章节按钮点不出弹窗。
    /// 官方推荐形态：单枚举驱动 `.sheet(item:)`，同一时刻最多呈现一个弹窗，行为确定。
    enum PlayerSheet: Identifiable, Equatable {
        case speed, chapters, sleepTimer, settings
        var id: Self { self }
    }

    @AppStorage("seek_step") private var step = 15
    @State private var night = false
    @State private var alternatives = false
    @State private var activeSheet: PlayerSheet?
    @State private var isFavorite = false
    /// v2.4.6：播放失败计数去抖（同一条错误只记一次）。
    @State private var recordedError: String?

    private var pm: PlaybackManager? { container?.playbackManager }

    private var bookKey: String { pm?.currentAlbum?.listeningKey ?? "" }
    private var remaining: Int64 {
        guard let pm, pm.speed > 0 else { return 0 }
        return Int64(Double(max(0, pm.durationMs - pm.currentPositionMs)) / Double(pm.speed))
    }
    @ViewBuilder private var bookmarks: some View {
        if let pm, let album = pm.currentAlbum, pm.currentChapters.indices.contains(pm.currentChapterIdx) {
            let chapter = pm.currentChapters[pm.currentChapterIdx]
            let mark = ListeningMark(chapter: chapter.chapterId, title: chapter.title, position: pm.currentPositionMs)
            let entries = ListeningLibrary.shared.bookmarks(album.listeningKey)
            Menu {
                Button("添加书签 · \(formatMs(mark.position))") {
                    ListeningLibrary.shared.toggle(mark, in: album.listeningKey)
                }.disabled(entries.contains { $0.id == mark.id })
                ForEach(entries) { entry in
                    Menu("\(entry.title) · \(formatMs(entry.position))") {
                        Button("从这里播放") { pm.playBookmark(entry) }
                            .disabled(!pm.currentChapters.contains { $0.chapterId == entry.chapter && $0.title == entry.title })
                        Button("删除书签", role: .destructive) {
                            ListeningLibrary.shared.toggle(entry, in: album.listeningKey)
                        }
                    }
                }
            } label: {
                Label("书签", systemImage: "bookmark")
            }
        }
    }

    var body: some View {
        NavigationStack {
            GeometryReader { geo in
                ScrollView {
                VStack(spacing: 14) {
                    CoverImage(url: pm?.coverUrl,
                               size: Self.coverSize(availableHeight: geo.size.height),
                               source: pm?.currentAlbum?.source)

                    if let pm {
                        ListeningActions(pm: pm, night: $night, alternatives: $alternatives)
                    }
                    VStack(spacing: 4) {
                        if let pm, !pm.currentChapters.isEmpty {
                            Text("第 \(pm.currentChapterIdx + 1) 章 / 共 \(pm.currentChapters.count) 章")
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                        Text(pm?.currentChapterTitle ?? "").font(.title2.bold()).lineLimit(2)
                            .multilineTextAlignment(.center).padding(.horizontal)
                    }

                    // v2.0.0：封面缩至 3/4 后整体布局上移，进度条落在屏幕中间偏下
                    Spacer(minLength: 0)

                    // v1.4.3 · P0（取证 D）：播放失败非阻断提示——不打断界面、可重试
                    //（此前 .failed 完全静默，点章失败用户无感知）
                    if let playbackError = pm?.playbackError {
                        VStack(spacing: 6) {
                            Text(playbackError)
                                .font(.caption)
                                .foregroundStyle(.red)
                                .multilineTextAlignment(.center)
                            Button {
                                pm?.retryCurrentChapter()
                            } label: {
                                Text("重试")
                                    .font(.caption.bold())
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 4)
                            }
                            .buttonStyle(.bordered)
                        }
                        .padding(.horizontal, 24)
                    }

                    // build 45 · CI 第一轮（反馈 2a）：加载中间态——点章到就绪之间
                    // 的可感知反馈；此前这段区间完全静默（H 空窗根因之一）。
                    if pm?.isChapterLoading == true, pm?.playbackError == nil {
                        Text("加载中…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    DotProgress(
                        value: (pm?.durationMs ?? 0) > 0 ? Double(pm?.currentPositionMs ?? 0) / Double(pm!.durationMs) : 0,
                        buffered: pm?.bufferedFraction ?? 0,
                        onSeek: { pct in
                            let pos = Int64(Double(pm?.durationMs ?? 0) * pct)
                            pm?.seek(to: pos)
                        }
                    )
                    .frame(height: 40)
                    .padding(.horizontal)

                    HStack {
                        Text(formatMs(pm?.currentPositionMs ?? 0)).font(.caption).monospacedDigit()
                            .accessibilityIdentifier("player_time_label")
                        Spacer()
                        if (pm?.durationMs ?? 0) > 0 {
                            Text("还需 \(formatMs(remaining))").font(.caption).monospacedDigit()
                            Spacer()
                        }
                        Text(formatMs(pm?.durationMs ?? 0)).font(.caption).monospacedDigit()
                    }
                    .padding(.horizontal)

                    // 播放器控制行 5 键：上/下章分列两端，15 秒后退/前进置于中间。
                    HStack(spacing: geo.size.width < 360 ? 10 : 20) {
                        Button { pm?.previousChapter() } label: {
                            Image(systemName: "backward.end.fill").font(.title)
                        }
                        .accessibilityLabel("上一章")
                        .accessibilityIdentifier("player_previous_chapter")
                        Button { pm?.seekRelative(-Int64(step * 1000)) } label: {
                            Image(systemName: "gobackward").font(.system(size: 30))
                                .overlay(Text("\(step)").font(.caption2.bold()))
                        }
                        .accessibilityLabel("后退\(step)秒")
                        .accessibilityIdentifier("player_seek_back_15")
                        Button { pm?.togglePlayPause() } label: {
                            Image(systemName: (pm?.isPlaying ?? false) ? "pause.circle.fill" : "play.circle.fill")
                                .font(.system(size: 76))
                        }
                        // build 45 · CI 第一轮（反馈 2c）：播放/暂停按钮此前只有 SF
                        // Symbol 无文本——XCUITest「暂停」断言永不命中（H 播放态判据
                        // 锚错）。补 accessibilityLabel（同时是 VoiceOver 正确行为）
                        // + 稳定 identifier。
                        .accessibilityLabel((pm?.isPlaying ?? false) ? "暂停" : "播放")
                        .accessibilityIdentifier("player_play_pause")
                        .onLongPressGesture(minimumDuration: 0.3, perform: { pm?.temporaryRate(true) }, onPressingChanged: { if !$0 { pm?.temporaryRate(false) } })
                        Button { pm?.seekRelative(Int64(step * 1000)) } label: {
                            Image(systemName: "goforward").font(.system(size: 30))
                                .overlay(Text("\(step)").font(.caption2.bold()))
                        }
                        .accessibilityLabel("前进\(step)秒")
                        .accessibilityIdentifier("player_seek_forward_15")
                        Button { pm?.nextChapter() } label: {
                            Image(systemName: "forward.end.fill").font(.title)
                        }
                        .accessibilityLabel("下一章")
                        .accessibilityIdentifier("player_next_chapter")
                    }
                    .foregroundStyle(.primary)

                    // 播放器页面调整：倍速入口统一收到底部一行。
                    HStack(spacing: 22) {
                        Button { activeSheet = .chapters } label: {
                            VStack(spacing: 2) {
                                Image(systemName: "list.bullet").font(.title2)
                                Text("章节").font(.caption)
                            }
                        }
                        .buttonStyle(.pressable)
                        Button { activeSheet = .sleepTimer } label: {
                            VStack(spacing: 2) {
                                Image(systemName: "moon.fill").font(.title2)
                                if let pm { SleepReadout(pm: pm).font(.caption) }
                            }
                        }
                        .buttonStyle(.pressable)
                        // Bug 2：收藏真实落库（原为本地 @State 切换，重启即失）
                        Button { toggleFavorite() } label: {
                            VStack(spacing: 2) {
                                Image(systemName: isFavorite ? "heart.fill" : "heart").font(.title2)
                                    .foregroundStyle(isFavorite ? Color.pink : Color.secondary)
                                Text("收藏").font(.caption)
                            }
                        }
                        .buttonStyle(.pressable)
                        // 播放器页面调整：倍速下移，与章节/定时置于同一行（第 4 位）

                        Button { activeSheet = .speed } label: {
                            VStack(spacing: 2) {
                                Text(ListeningLibrary.rate(pm?.speed ?? 1.0))
                                    .font(.caption).monospacedDigit()
                                Text("倍速").font(.caption)
                            }
                        }
                        .buttonStyle(.pressable)
                        Button { activeSheet = .settings } label: {
                            VStack(spacing: 2) {
                                Image(systemName: "gearshape").font(.title2)
                                Text("跳过").font(.caption)
                            }
                        }
                        .buttonStyle(.pressable)
                    }
                    .foregroundStyle(.secondary)

                    // v2.0.0：底部只留少量弹性，上方 Spacer 吸收剩余高度
                    Spacer(minLength: 0)
                        .frame(maxHeight: 36)
                }
                .frame(width: geo.size.width).frame(minHeight: geo.size.height)
                }
                .background(LinearGradient(colors: [Color.accentColor.opacity(0.12), Color(.systemBackground)], startPoint: .top, endPoint: .center))
            }
            .fullScreenCover(isPresented: $night) { if let pm { BedtimeView(pm: pm) } }
            .sheet(isPresented: $alternatives) { if let pm { EditionPicker(pm: pm) } }
            .navigationTitle(pm?.currentAlbumTitle ?? "")
            .navigationBarTitleDisplayMode(.inline)
            // v2.4.6：新的播放失败（错误文案变化）记一次匿名计数，不含原文。
            .onChange(of: pm?.playbackError) { _, err in
                guard let err, err != recordedError else { return }
                recordedError = err
                let code = err.contains("付费") || err.contains("VIP") ? "PAID"
                    : err.contains("网络") || err.contains("连接") ? "NETWORK" : "PLAYBACK"
                UsageTracker.shared.recordPlayFailure(code)
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { bookmarks }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            // build 23：四个 `.sheet(isPresented:)` 合并为单枚举驱动的 `.sheet(item:)`——
            // 同一视图链上多个 sheet 修饰符只有最后挂载的可靠生效（SwiftUI 已知限制），
            // build 22 真机表现为倍速/章节弹窗点不出来；`sheet(item:)` 是官方推荐形态。
            // ShareLink 与 .task 保持不动（非弹窗呈现机制）。
            // build 26（倍速真机隔离设计）：弹窗内容闭包改为**呈现时非可选捕获**——
            // 原四个 case 读写全走 pm?.xxx 可选链，pm 为 nil 时静默无操作（与真机现象
            // 「面板弹出正常、选择后按钮数字与语速均不变」完全吻合，静态审查无法区分）。
            // 捕获非可选引用后：pm 非 nil 则写入链路无静默失败可能；
            // pm 为 nil 则直接显示诊断视图（用户截图即定位断点）。
            .sheet(item: $activeSheet) { sheet in
                Group {
                    if let pm {
                        switch sheet {
                        case .speed:
                            SpeedSheet(speed: Binding(
                                get: { pm.speed },
                                set: { pm.speed = $0 }
                            )) { s in pm.speed = s }
                        case .chapters:
                            ChapterListSheet(
                                chapters: pm.currentChapters,
                                // 用真实章序号定位当前项（原按标题匹配，同名章节会错位）
                                currentIdx: pm.currentChapterIdx,
                                completed: ListeningLibrary.shared.completed(bookKey)
                            ) { idx in
                                pm.playChapter(at: idx)
                            }
                        case .sleepTimer:
                            // build 21 · 反馈 1（Bug A）：定时弹窗接线——逻辑复用 build 20 已修好的
                            // applySleepTimer 三模式体系。
                            SleepTimerSheet(
                                config: Binding(
                                    get: { pm.sleepConfig },
                                    set: { c in pm.applySleepTimer(config: c) }
                                )
                            ) { c in
                                pm.applySleepTimer(config: c)
                            }
                        case .settings:
                            // build 21 · 反馈 1（Bug A）：设置面板接线——播放模式
                            // （顺序/单曲循环/列表循环），逻辑在 PlaybackManager.chapterFinishedAction。
                            // build 25（对齐安卓 v1.3.0 item 8）：新增片头/片尾跳过接线——
                            // 读当前书秒数、拖动结束落值（按书持久化，换书自动刷新）。
                            // build 27：设置面板删除播放模式入口（面板仅保留片头/片尾跳过）；
                            // 播放模式枚举与决策逻辑保留在 PlaybackManager 不动。
                            PlayerSettingsSheet(
                                introSec: pm.introSkipSeconds,
                                outroSec: pm.outroSkipSeconds,
                                onIntroChange: { sec in pm.setIntroSkip(sec) },
                                onOutroChange: { sec in pm.setOutroSkip(sec) }
                            )
                        }
                    } else {
                        // build 26 诊断占位：真机上若出现此视图 = pm 在弹窗上下文为 nil
                        //（写入链路死亡的可选链分支被显式化），请截图反馈直接定位。
                        ContentUnavailableView("播放器未就绪", systemImage: "exclamationmark.triangle",
                            description: Text("诊断信息：播放管理器为空，请截图反馈"))
                    }
                }
            }
        }
        .task(id: favoriteKey) {
            // Bug 2：收藏态从数据库初始化（原为固定 false）
            await refreshFavorite()
        }
    }

    /// 收藏定位键：当前专辑变化时重新查库
    private var favoriteKey: String {
        "\(pm?.currentAlbum?.source ?? "")|\(pm?.currentAlbum?.albumId ?? 0)"
    }

    private func refreshFavorite() async {
        guard let album = pm?.currentAlbum,
              let repo = container?.albumRepository else { return }
        isFavorite = await repo.isFavorite(src: album.source, albumId: album.albumId)
    }



    private func toggleFavorite() {
        guard let album = pm?.currentAlbum,
              let repo = container?.albumRepository else { return }
        Task {
            if isFavorite {
                await repo.removeFavorite(src: album.source, albumId: album.albumId,
                                          detailPath: album.detailPath)
            } else {
                await repo.addFavorite(album: album)
            }
            // 以库为准回读，避免并发态错位
            isFavorite = await repo.isFavorite(src: album.source, albumId: album.albumId)
        }
    }

    /// 一页布局封面尺寸：为标题/进度/控制/功能区预留约 300pt，剩余空间给封面，
    /// 夹在 120–280pt 之间，避免小屏溢出或大屏封面过大。
    private static func coverSize(availableHeight h: CGFloat) -> CGFloat {
        // v2.0.0：封面缩小到原先的 3/4（280→210，上限同步收敛）
        min(230, max(100, h - 435))
    }

    func formatMs(_ ms: Int64) -> String {
        let sec = ms / 1000
        let m = sec / 60
        let s = sec % 60
        return String(format: "%02d:%02d", m, s)
    }

    /// build 21 · 反馈 1：ShareLink 的分享文案。
    private var shareText: String {
        let title = pm?.currentAlbumTitle ?? ""
        return title.isEmpty ? "推荐一个听书 App" : "我在听《\(title)》，推荐给你"
    }
}
