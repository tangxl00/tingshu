import SwiftUI
import SwiftData
import UIKit

struct ContentView: View {
    static func startTab(_ defaults: UserDefaults = .standard) -> Int {
        // 旧版的首页和书架都回到新书架，发现和我的沿用原选择。
        if let tab = defaults.object(forKey: "start_tab_v2") as? Int, (0...3).contains(tab) { return tab }
        let old = defaults.integer(forKey: "start_tab")
        return old == 1 || old == 3 ? old : 0
    }

    @State private var selectedTab = ContentView.startTab()
    @State private var showPlayer = false
    @Environment(\.appContainer) private var container
    /// v2.1.9：从后台恢复前台时触发短节流更新检测（冷启动走 .task 无条件检测）。
    @Environment(\.scenePhase) private var scenePhase
    /// build 21 · 反馈 3（增强 1）：启动恢复只跑一次
    @State private var didRestoreOnLaunch = false
    /// v2.1.3：自动更新检测独立守卫——与原启动恢复守卫分离，避免恢复流程卡住
    /// 或 .task 被取消时连带丢失更新检测。
    @State private var didAutoCheckOnLaunch = false
    /// 开屏动态封面：期间并行预热音源与检测更新，失败不阻塞进主页。
    @State private var showSplash = true
    /// 预热就绪信号：SplashView 据此在最小展示后提前结束，未就绪走 3s 兜底。
    @State private var preloadReady = false
    // 宽限期内继续使用「我的」红点标记，
    // 由用户主动进入「我的」→「检查更新」才展开面板（见 MineScreen）。
    /// v2.1.5：「我的」Tab 红点——与 MineScreen 同源的更新标记。
    @AppStorage("updateAvailableVersion") private var updateAvailableVersion = ""
    private var hasUpdateBadge: Bool {
        !updateAvailableVersion.isEmpty && updateAvailableVersion != UpdateInfo.currentVersion
    }

    private var mainTabs: some View {
        ZStack {
            TabView(selection: $selectedTab) {
                ShelfScreen()
                    .tabItem { Label("书架", systemImage: "books.vertical") }
                    .tag(0)

                DiscoverScreen(
                    onOpenAlbum: { _ in },
                    onOpenPlayer: { showPlayer = true }
                )
                .tabItem {
                    Image(systemName: "safari")
                    Text("发现")
                }
                .tag(1)

                HotScreen()
                    .tabItem { Label("热榜", systemImage: "flame") }
                    .tag(2)

                // v2.3.0：更新红点改用 iOS 17 原生 `.badge`，挂在 tab 内容视图上。
                // 旧实现在 tabItem 的 Image 上 .overlay + .offset(x:5,y:-4) 画 Circle：
                // tabItem 图标由系统按 template 渲染并裁剪到图标 bounds，overlay 超出部分被裁掉，
                // 且 tabItem 快照不随 @AppStorage 变化刷新——用户「有更新仍看不到红点」的根因。
                // .badge 由系统绘制在 tab bar 角标位，随 hasUpdateBadge 实时刷新，不会被裁剪。
                MineScreen()
                .badge(hasUpdateBadge ? 1 : 0)
                .tabItem {
                    Image(systemName: "person.crop.circle")
                    Text("我的")
                }
                .tag(3)
            }

            // Mini Player Bar overlay above Tab Bar
            VStack {
                Spacer()
                MiniPlayerBar(onTap: {
                    showPlayer = true
                })
                .padding(.bottom, 49) // Tab bar height
            }
            .ignoresSafeArea(.keyboard)

            // v2.2.5：启动/回前台不再弹更新面板——红点引导用户主动进「我的」检查更新。
            if showSplash {
                SplashView(onDone: {
                    withAnimation { showSplash = false }
                }, isReady: $preloadReady)
                .zIndex(200)
            }
        }
        .sheet(isPresented: $showPlayer) {
            PlayerScreen()
        }
        // 点章节后由子页面直接唤起播放器，无需逐层透传闭包。
        .environment(\.openPlayer, { showPlayer = true })
        // build 21 · 反馈 3（增强 1）：打开 App 自动记忆上次播放——载入最新一条历史，
        // 重建完整章节队列并定位到上次进度，迷你条显示但不自动出声（用户点播放才播）。
        // v2.0.10：快捷入口 URL 点击 → 广播动作（onOpenURL 只能挂 View，不能挂 Scene）
        .onOpenURL { url in
            // v2.2.6：网关 token 深链优先处理（tingshu://settoken?jwt=...）。
            // v2.3.4：深链 token 用本地强校验 isExact 通过即保存，验签不阻断。
            // v2.3.3 曾要求 verify 通过才落库，但验签依赖固定章节 section=29506622，
            // 该章节失效返回 403 → unknown → 拒绝保存，深链彻底失效。
            // 单字符替换漏网码由播放时 401 TOKEN_INVALID 自动清除兜底。
            if let jwt = HomeShortcuts.gatewayToken(from: url),
               GatewayTokenStore.isExact(jwt) {
                GatewayTokenStore.save(jwt)
                return
            }
            guard let action = HomeShortcuts.action(for: url) else { return }
            NotificationCenter.default.post(
                name: .homeShortcutAction, object: action)
        }
        // v2.0.10：快捷入口动作响应（继续收听/搜索）
        .onReceive(NotificationCenter.default.publisher(for: .homeShortcutAction)) { note in
            guard let action = note.object as? String else { return }
            switch action {
            case HomeShortcuts.actionResume:
                showPlayer = true
            case HomeShortcuts.actionSearch:
                selectedTab = 1
            default:
                break
            }
        }
    }

    var body: some View {
        // 切换根内容时同时移除播放器、子页面与快捷入口。启动任务挂在稳定的外层，
        // 规则失效后无需重新预热或重新执行历史恢复。
        ZStack {
            if let update = UpdateGate.shared.required {
                ForcedUpdateScreen(update: update, gate: UpdateGate.shared)
                    .onAppear {
                        showPlayer = false
                        showSplash = false
                    }
            } else {
                mainTabs
            }
        }
        .task {
            // 开屏窗口内并行预热：更新检测 + 音源发现页第一页；完成后回写就绪信号，
            // SplashView 在最小展示后即可提前进主页（未就绪走 3s 兜底）。
            // 测试宿主跳过真网络并直接置就绪，避免 CI 用例被预热请求拖慢/污染。
            if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil,
               let container {
                container.shelfUpdates.startIfNeeded(container: container)
                Task {
                    await LaunchPreloader.run(container: container)
                    await MainActor.run { preloadReady = true }
                }
            } else {
                await MainActor.run { preloadReady = true }
            }
            // v2.1.3：自动更新检测独立发起——原实现排在启动恢复调用之后，
            // 且共用 didRestoreOnLaunch 守卫：冷启动恢复要真网络拉章节，
            // 一旦卡住/失败，或 `.task` 被视图重渲染取消，检测即永久丢失（用户反馈
            // 「打开软件后并未触发自动检测更新」）。改为进入 .task 即用非结构化
            // Task 发出，不受恢复流程阻塞，也不继承 .task 的取消传播。
            // v2.4.6：冷启动即启动匿名统计定时上报（测试宿主在 start() 内跳过）。
            UsageTracker.shared.start()
            if !didAutoCheckOnLaunch,
               ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil {
                didAutoCheckOnLaunch = true
                UpdateGate.shared.observeNetwork { [weak player = container?.playbackManager] blocked in
                    player?.setUpdateRequired(blocked)
                }
                Task {
                    // 宽限期内维持原有「我的」红点，只有到期策略能替换根界面。
                    _ = await AppUpdate.autoCheckOnLaunch()
                }
            }
            guard !didRestoreOnLaunch else { return }
            didRestoreOnLaunch = true
            // build 56 · P1-B：单测宿主（test host）就是 App 本体，冷启动同样
            // 会走到这段恢复逻辑——若磁盘 store 里有播放历史（如 UITest 阶段
            // 真实播放写入），单测宿主每次启动都会真网络拉章节 +
            // prepareQueue(silentWrite:) 在测试进程里武装整套 AV 播放机器
            // （占位 URI + resourceLoader + watchdog + 网络解析），随进程长寿
            // 运行形成竞态雷（b36 定性过的 EXC 级事故类）。测试环境跳过启动
            // 恢复：XCTest 宿主进程必然设置该环境变量；生产不受影响。
            // 守卫：Build29RegressionTests.testStartupRestoreSkipsTestHostEnvironment。
            guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil
                else { return }
            await restoreLastSession()
        }
        // v2.1.9：从后台恢复前台时补一次更新检测（30 分钟短节流，AppUpdate 内部）。
        // 冷启动已由上面的 .task 无条件检测；这里覆盖「App 常驻后台、新版本发布后
        // 用户从后台切回」的场景。测试宿主跳过真网络。
        .onChange(of: scenePhase) { _, newPhase in
            // v2.4.6：退后台立即上报匿名使用统计；回前台启动定时上报。
            if newPhase == .background {
                UsageTracker.shared.flushOnBackground()
            } else if newPhase == .active {
                UsageTracker.shared.start()
            }
            guard newPhase == .active,
                  ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil
            else { return }
            Task {
                // 普通检查节流期间也要重新验证强制更新规则。
                _ = await AppUpdate.autoCheckOnForeground()
            }
        }
    }

    /// 启动恢复：读最新一条 HistoryModel → HistoryResumePlanner 重建队列 →
    /// prepareQueue（不调 play()）。拉取失败降级单章（planner 内建）。
    /// 无历史 / 无容器（预览态）保持现状不动。
    private func restoreLastSession() async {
        guard let container else { return }
        let ctx = container.modelContainer.mainContext
        let descriptor = FetchDescriptor<HistoryModel>(
            predicate: HistoryModel.visibleHistory,
            sortBy: [SortDescriptor(\.updatedAt, order: .reverse)])
        guard let latest = try? ctx.fetch(descriptor).first else { return }
        let clearedAt = ListeningLibrary.shared.historyClearedAt

        let album = Album(
            albumId: latest.albumId, title: latest.albumTitle, author: nil, teller: nil,
            coverUrl: latest.coverUrl, intro: nil, category: nil, categoryId: nil,
            type: nil, typeId: nil, status: nil, chapterCount: nil,
            updatedAt: nil, playCount: nil, available: true,
            source: latest.src, detailPath: latest.detailPath
        )
        let router = container.sourceRouter
        let planner = HistoryResumePlanner(fetchChapters: { src, albumId, detailPath in
            // sourceRouter 为非可选值（CI 编译错误修正：guard let 不成立），直接使用
            return try await router.chapters(src: src, albumId: albumId, detailPath: detailPath)
        })
        let outcome = await planner.plan(
            src: latest.src, albumId: latest.albumId, detailPath: latest.detailPath,
            chapterIdx: latest.chapterIdx, chapterTitle: latest.chapterTitle
        )
        // 恢复不出声：prepareQueue 只装载（autoPlay:false），不调用 play()。
        // 迷你播放条由 currentAlbum 驱动自然显示，用户点播放续听。
        // build 54 · 需求 c（1 基源早一章缺陷修复）：`HistoryResumePlanner.locate`
        // 给出的是**数组位置（0 基）**，旧实现传 `startIdx:` 会被当成「章 index 值」
        // 再匹配一次——1 基源上位置 k-1 命中章号 k-1，启动恢复稳定早一章。
        // 现显式走 `start:` 的 `.arrayPosition`，不做二次猜测。
        // 请求目录期间可能已经清空历史，不能再加载之前的书。
        guard clearedAt == ListeningLibrary.shared.historyClearedAt,
              container.playbackManager.currentAlbum == nil else { return }
        switch outcome {
        // build 54 · 需求 c：启动恢复同样 silentWrite——恢复是「读取历史」而非「产生进度」，
        // 若照写会把本书 updatedAt 顶成「现在」，覆盖用户上次真实收听的位置，
        // 下次打开书就会定位到本次装载点而非上次收听点。用户真点播放才落历史。
        case .fullQueue(let chapters, _):
            guard let startIdx = ListeningLibrary.verifiedPosition(in: chapters, index: latest.chapterIdx, title: latest.chapterTitle) else { return }
            container.playbackManager.prepareQueue(
                album: album, chapters: chapters,
                start: .arrayPosition(startIdx), startPosMs: ListeningLibrary.resume(latest.positionMs, since: latest.updatedAt),
                silentWrite: true
            )
        case .singleChapter(let chapter):
            let key = PlayUri.build(src: latest.src, albumId: latest.albumId, chapterIdx: latest.chapterIdx)
            guard ChapterAudioCache.shared.cachedFileURL(forKey: key) != nil else { return }
            container.playbackManager.prepareQueue(
                album: album, chapters: [chapter],
                start: .arrayPosition(0), startPosMs: ListeningLibrary.resume(latest.positionMs, since: latest.updatedAt),
                silentWrite: true
            )
        }
    }
}
