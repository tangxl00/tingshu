import SwiftUI
import SwiftData
import UIKit

struct ContentView: View {
    @State private var selectedTab = 1
    @State private var showPlayer = false
    @Environment(\.appContainer) private var container
    /// v2.1.9：从后台恢复前台时触发短节流更新检测（冷启动走 .task 无条件检测）。
    @Environment(\.scenePhase) private var scenePhase
    /// build 21 · 反馈 3（增强 1）：启动恢复只跑一次
    @State private var didRestoreOnLaunch = false
    /// v2.1.3：自动更新检测独立守卫——与原启动恢复守卫分离，避免恢复流程卡住
    /// 或 .task 被取消时连带丢失更新检测。
    @State private var didAutoCheckOnLaunch = false
    /// v2.1.5：启动检测到新版本时主动弹窗提示（此前只写标记，用户感知不到）。
    @State private var launchUpdateInfo: UpdateInfo?
    // v2.2.3：启动弹窗对齐「读书」三按钮——下载镜像选择（与「我的」页同源）。
    @State private var launchMirrorIndex = 0
    // v2.2.1：对齐「读书」——用户点「暂不更新」后同版本不再主动弹窗（红点仍保留）。
    @AppStorage("updateDismissedVersion") private var dismissedVersion = ""
    /// v2.1.5：「我的」Tab 红点——与 MineScreen 同源的更新标记。
    @AppStorage("updateAvailableVersion") private var updateAvailableVersion = ""
    private var hasUpdateBadge: Bool {
        !updateAvailableVersion.isEmpty && updateAvailableVersion != UpdateInfo.currentVersion
    }

    var body: some View {
        ZStack {
            TabView(selection: $selectedTab) {
                ShelfScreen(
                    onOpenPlayer: { showPlayer = true }
                )
                .tabItem {
                    Image(systemName: "books.vertical")
                    Text("书架")
                }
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
                .tabItem {
                    Image(systemName: "flame")
                    Text("热播")
                }
                .tag(2)

                MineScreen()
                .tabItem {
                    // v2.1.5：有新版本时「我的」Tab 显示红点（与「检查更新」行徽标同源）。
                    Image(systemName: "person.crop.circle")
                        .overlay(alignment: .topTrailing) {
                            if hasUpdateBadge {
                                Circle()
                                    .fill(Color.red)
                                    .frame(width: 8, height: 8)
                                    .offset(x: 5, y: -4)
                            }
                        }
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

            // v2.2.3：启动/回前台自动检测弹窗对齐「读书」——三按钮页内面板，
            // 与「我的」页 MineScreen.updateDialog 同源样式（立即更新/备用直链/暂不更新）。
            if let info = launchUpdateInfo {
                launchUpdateDialog(info)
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
        .task {
            // v2.1.3：自动更新检测独立发起——原实现排在启动恢复调用之后，
            // 且共用 didRestoreOnLaunch 守卫：冷启动恢复要真网络拉章节，
            // 一旦卡住/失败，或 `.task` 被视图重渲染取消，检测即永久丢失（用户反馈
            // 「打开软件后并未触发自动检测更新」）。改为进入 .task 即用非结构化
            // Task 发出，不受恢复流程阻塞，也不继承 .task 的取消传播。
            // 6h 节流在 AppUpdate 内部，重复触发无副作用；测试宿主跳过真网络。
            if !didAutoCheckOnLaunch,
               ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil {
                didAutoCheckOnLaunch = true
                Task {
                    // v2.1.5：拿到更新结果即主动弹窗；此前返回值被丢弃，用户看不到提示。
                    if let info = await AppUpdate.autoCheckOnLaunch(),
                       dismissedVersion != info.displayVersion {
                        launchUpdateInfo = info
                    }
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
            guard newPhase == .active,
                  ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil
            else { return }
            Task {
                if let info = await AppUpdate.autoCheckOnForeground(),
                   dismissedVersion != info.displayVersion {
                    launchUpdateInfo = info
                }
            }
        }
    }

    // MARK: - v2.2.3 启动/前台更新弹窗（对齐「读书」三按钮形式）

    /// 与 MineScreen.updateDialog 同源：versionLine + changelog + 三按钮。
    private func launchUpdateDialog(_ info: UpdateInfo) -> some View {
        ZStack {
            Color.black.opacity(0.38).ignoresSafeArea()
            VStack(alignment: .leading, spacing: 0) {
                Text("发现新版本")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(.primary)
                Text(info.versionLine)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .padding(.top, 4)

                ScrollView {
                    Text(info.changelog.isEmpty ? "暂无更新说明" : info.changelog)
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                        .background(Color(uiColor: .secondarySystemBackground))
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                }
                .frame(maxHeight: 220)
                .padding(.top, 14)

                // iOS 安装包未签名：给出候选下载源（点选打开浏览器下载后自签）。
                let candidates = info.ipaCandidates
                if !candidates.isEmpty {
                    Text("安装包下载源（点选下载后需自签）")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.top, 10)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(candidates.indices, id: \.self) { idx in
                                Button {
                                    launchMirrorIndex = idx
                                    if let u = URL(string: candidates[idx]) {
                                        UIApplication.shared.open(u)
                                    }
                                } label: {
                                    HStack(alignment: .top, spacing: 6) {
                                        Image(systemName: launchMirrorIndex == idx
                                              ? "checkmark.circle.fill" : "circle")
                                            .font(.system(size: 12))
                                            .foregroundStyle(launchMirrorIndex == idx ? .blue : .secondary)
                                        Text(idx == candidates.count - 1
                                             ? "原直链 · \(candidates[idx])"
                                             : "加速 \(idx + 1) · \(candidates[idx])")
                                            .font(.system(size: 10))
                                            .foregroundStyle(launchMirrorIndex == idx ? .primary : .tertiary)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .frame(maxHeight: 100)
                    .padding(.top, 4)
                }

                // 读书三按钮：立即更新（主）/ GitHub 备用直链 / 暂不更新
                Button {
                    launchOpenDownload(info)
                } label: {
                    Text(info.ipaUrl == nil
                         ? "前往下载 · v\(info.displayVersion)"
                         : "立即更新 · v\(info.displayVersion)")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(Color.primary)
                        .foregroundStyle(Color(uiColor: .systemBackground))
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                }
                .padding(.top, 18)

                HStack(spacing: 12) {
                    Button {
                        launchUpdateInfo = nil
                        if let u = URL(string: info.htmlUrl) {
                            UIApplication.shared.open(u)
                        }
                    } label: {
                        Text("GitHub 备用直链")
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(Color(uiColor: .secondarySystemBackground))
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                    }
                    Button {
                        // 暂不更新：记住版本，同版本不再主动弹窗（红点仍保留）
                        dismissedVersion = info.displayVersion
                        launchUpdateInfo = nil
                    } label: {
                        Text("暂不更新")
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(Color(uiColor: .secondarySystemBackground))
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                    }
                }
                .padding(.top, 8)
            }
            .padding(22)
            .background(Color(uiColor: .systemBackground))
            .clipShape(RoundedRectangle(cornerRadius: 22))
            .padding(.horizontal, 28)
        }
    }

    @MainActor
    private func launchOpenDownload(_ info: UpdateInfo) {
        launchUpdateInfo = nil
        let candidates = info.ipaCandidates
        let target = candidates.indices.contains(launchMirrorIndex)
            ? candidates[launchMirrorIndex]
            : (info.ipaDownloadURL ?? info.ipaUrl ?? info.htmlUrl)
        guard let url = URL(string: target) else { return }
        UIApplication.shared.open(url)
    }

    /// 启动恢复：读最新一条 HistoryModel → HistoryResumePlanner 重建队列 →
    /// prepareQueue（不调 play()）。拉取失败降级单章（planner 内建）。
    /// 无历史 / 无容器（预览态）保持现状不动。
    private func restoreLastSession() async {
        guard let container else { return }
        let ctx = container.modelContainer.mainContext
        let descriptor = FetchDescriptor<HistoryModel>(
            sortBy: [SortDescriptor(\.updatedAt, order: .reverse)])
        guard let latest = try? ctx.fetch(descriptor).first else { return }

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
        switch outcome {
        // build 54 · 需求 c：启动恢复同样 silentWrite——恢复是「读取历史」而非「产生进度」，
        // 若照写会把本书 updatedAt 顶成「现在」，覆盖用户上次真实收听的位置，
        // 下次打开书就会定位到本次装载点而非上次收听点。用户真点播放才落历史。
        case .fullQueue(let chapters, let startIdx):
            container.playbackManager.prepareQueue(
                album: album, chapters: chapters,
                start: .arrayPosition(startIdx), startPosMs: latest.positionMs,
                silentWrite: true
            )
        case .singleChapter(let chapter):
            // 降级单章：数组只有一章，位置恒为 0
            container.playbackManager.prepareQueue(
                album: album, chapters: [chapter],
                start: .arrayPosition(0), startPosMs: latest.positionMs,
                silentWrite: true
            )
        }
    }
}
