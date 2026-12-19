import SwiftUI
import SwiftData
import UIKit
import PhotosUI

struct MineScreen: View {
    @Environment(\.appContainer) private var container
    /// 优化·播放历史入口：最近一条收听记录
    @Query(sort: \HistoryModel.updatedAt, order: .reverse) private var histories: [HistoryModel]
    @State private var showSourceManage = false
    @State private var checkingUpdate = false
    /// v2.0.13：检查更新发现新版本后记住目标版本，在「检查更新」行常驻「有更新」提示。
    /// 值等于当前版本时提示自动消失（升级完成后无需手动清除）。
    @AppStorage("updateAvailableVersion") private var updateAvailableVersion = ""
    @State private var updateInfo: UpdateInfo?
    @State private var showUpdateDialog = false
    @State private var showDownloadURL = false
    /// 自动检测结果在「我的」页只自动展开一次，避免每次进页重复打云函数。
    @State private var didAutoPresentUpdate = false
    // v2.0.6：下载镜像选择（0 = 首选镜像，最后一个 = 原直链）
    @State private var mirrorIndex = 0
    // v2.4.7：主按钮改为跳浏览器打开选中镜像直链；复制下载链接仍作兜底。
    @State private var copiedDownloadLink = false
    @State private var showingMessage = false
    @State private var updateMessage = ""
    // v2.4.2：「暂不更新」仅当次启动有效——重新进入 App 后失效，正常提示新版本。
    @State private var dismissedVersion = ""
    // v2.0.5：缓存清理模块
    @State private var cacheBytes: Int64 = 0
    @State private var showClearCacheConfirm = false
    @State private var cacheMessage = ""
    @State private var showCacheMessage = false
    // 优化·缓存清理量化：记录上次清理时间与释放量，清理后一并返回给用户。
    @AppStorage("cacheLastClearedAt") private var cacheLastClearedAt: Double = 0
    @AppStorage("cacheLastFreedBytes") private var cacheLastFreedBytes: Int64 = 0
    // v2.0.7：建议反馈（Telegram Bot 接收）
    @State private var showFeedbackComposer = false
    @State private var feedbackDraft = ""
    @State private var sendingFeedback = false
    @State private var feedbackMessage = ""
    @State private var showFeedbackMessage = false

    /// v2.0.13：记住的版本与当前版本不同即视为有更新（升级后自动消失）。
    private var hasNewerVersion: Bool {
        !updateAvailableVersion.isEmpty && updateAvailableVersion != UpdateInfo.currentVersion
    }

    /// 展示版本号：动态读 Bundle 的 CFBundleShortVersionString / CFBundleVersion，
    /// 与 project.yml 构建设置永远同源，杜绝静态字面量漂移。
    static var displayVersion: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let short = info["CFBundleShortVersionString"] as? String ?? "unknown"
        let build = info["CFBundleVersion"] as? String ?? "unknown"
        return "\(short) (\(build))"
    }

    var body: some View {
        NavigationStack {
            List {
                // v2.4.8 · 听书数据三列卡（大数字 + 小标签，首屏即见）。
                Section("听书数据") {
                    // 优化·数据卡点击进详情：近 7 天趋势
                    NavigationLink {
                        ListeningTrendScreen()
                    } label: {
                        HStack(spacing: 0) {
                            VStack(spacing: 4) {
                                Text(formatTime(container?.listeningTimeStore.totalMs ?? 0))
                                    .font(.headline)
                                Text("总时长")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity)
                            VStack(spacing: 4) {
                                Text(formatTime(container?.listeningTimeStore.todayMs ?? 0))
                                    .font(.headline)
                                Text("今日时长")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity)
                            VStack(spacing: 4) {
                                Text("\(container?.listeningTimeStore.streakDays ?? 0) 天")
                                    .font(.headline)
                                Text("连续听书")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .padding(.vertical, 4)
                    }
                    // 优化·播放历史入口：数据卡区直达最近收听
                    if let latest = histories.first {
                        Button {
                            openRecentHistory(latest)
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "clock.arrow.circlepath")
                                    .foregroundStyle(.accent)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("最近收听")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    Text(latest.albumTitle.isEmpty ? "继续播放" : latest.albumTitle)
                                        .font(.subheadline)
                                        .lineLimit(1)
                                }
                                Spacer()
                                Image(systemName: "play.circle")
                                    .foregroundStyle(.accent)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.pressable)
                    }
                }

                // v2.4.8 · 7 个单条目分组压为「常用」「关于」两组。
                Section("常用") {
                    NavigationLink("外观模式") {
                        ThemePickerScreen()
                    }
                    NavigationLink("音源管理") {
                        SourceManageScreen()
                    }
                    Button {
                        showClearCacheConfirm = true
                    } label: {
                        HStack {
                            Label("清理缓存", systemImage: "trash.circle")
                            Spacer()
                            VStack(alignment: .trailing, spacing: 2) {
                                Text("当前 \(CacheCleaner.format(cacheBytes))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                if cacheLastClearedAt > 0 {
                                    Text("上次清理 \(Self.formatClearDate(cacheLastClearedAt)) · 释放 \(CacheCleaner.format(cacheLastFreedBytes))")
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)
                                }
                            }
                        }
                    }
                    .buttonStyle(.pressable)
                    Button {
                        showFeedbackComposer = true
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Label("建议反馈", systemImage: "envelope")
                            Text("想法与问题，欢迎反馈")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        // contentShape(Rectangle()) 让整行成为可点热区。
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.pressable)
                }

                Section("关于") {
                    Button {
                        Task { await checkUpdate() }
                    } label: {
                        HStack {
                            Label(checkingUpdate ? "正在检查…" : "检查更新", systemImage: "arrow.triangle.2.circlepath")
                            if hasNewerVersion {
                                Text("有更新")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.orange)
                                    .clipShape(Capsule())
                            }
                            Spacer()
                            if checkingUpdate {
                                ProgressView()
                            } else {
                                Text("当前 v\(UpdateInfo.currentVersion)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .buttonStyle(.pressable)
                    .disabled(checkingUpdate)

                    if showUpdateDialog, let info = updateInfo {
                        updateDialog(info)
                            .listRowInsets(EdgeInsets(top: 12, leading: 12, bottom: 12, trailing: 12))
                            .listRowBackground(Color.clear)
                    }
                    NavigationLink("关于") {
                        AboutScreen()
                    }
                }
            }
            // v2.0.0：去掉顶部大标题，内容整体上移
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                cacheBytes = CacheCleaner.cacheSizeBytes()
                // 冷启动/开屏预加载已检测到新版本（红点），进入「我的」时展开卡片提示。
                // 用户点过「暂不更新」的同版本不再自动展开；每个页面实例只自动展开一次。
                if hasNewerVersion, !didAutoPresentUpdate,
                   dismissedVersion != updateAvailableVersion, updateInfo == nil {
                    didAutoPresentUpdate = true
                    Task { await checkUpdate() }
                }
            }
        }
        .alert("检查更新", isPresented: $showingMessage) {
            Button("好", role: .cancel) {}
        } message: {
            Text(updateMessage)
        }
        // v2.0.7：建议反馈编辑面板 + 发送结果
        .sheet(isPresented: $showFeedbackComposer) {
            FeedbackComposerView(draft: $feedbackDraft,
                                 isSending: $sendingFeedback,
                                 onSend: { submitFeedback() },
                                 onSendWithImage: { data in submitFeedback(imageData: data) })
        }
        .alert("建议反馈", isPresented: $showFeedbackMessage) {
            Button("好", role: .cancel) {}
        } message: {
            Text(feedbackMessage)
        }
        // v2.0.5：缓存清理确认 + 结果提示
        .alert("清理缓存", isPresented: $showClearCacheConfirm) {
            Button("取消", role: .cancel) {}
            Button("清理", role: .destructive) {
                let freed = CacheCleaner.clear()
                cacheBytes = CacheCleaner.cacheSizeBytes()
                cacheLastFreedBytes = freed
                cacheLastClearedAt = Date().timeIntervalSince1970
                cacheMessage = "已释放 \(CacheCleaner.format(freed)) 缓存\n上次清理：\(Self.formatClearDate(cacheLastClearedAt))"
                showCacheMessage = true
            }
        } message: {
            Text("将清理临时缓存（音频预取、封面图片、发现缓存），不影响已添加的离线下载与收听记录。")
        }
        .alert("清理缓存", isPresented: $showCacheMessage) {
            Button("好", role: .cancel) {}
        } message: {
            Text(cacheMessage)
        }
    }

    @MainActor
    private func checkUpdate() async {
        guard !checkingUpdate else { return }
        checkingUpdate = true
        defer { checkingUpdate = false }
        do {
            let info = try await AppUpdate.check()
            updateInfo = info
            if info.hasNewer {
                // v2.2.1：记住目标版本，「检查更新」行常驻「有更新」提示
                updateAvailableVersion = info.displayVersion
                // v2.4.2：「暂不更新」仅当次有效——同版本本次启动内不再弹卡片，
                // 也不弹「已暂不更新」提醒窗（用户反馈重复打扰）。
                showDownloadURL = false
                showUpdateDialog = dismissedVersion != info.displayVersion
            } else {
                updateAvailableVersion = ""
                updateMessage = "已是最新版本 v\(UpdateInfo.currentVersion) · 中转加速，GitHub 归档"
                showingMessage = true
            }
        } catch {
            updateMessage = error.localizedDescription
            showingMessage = true
        }
    }

    @MainActor
    private func submitFeedback(imageData: Data? = nil) {
        if let data = imageData {
            sendingFeedback = true
            Task {
                defer { sendingFeedback = false }
                do {
                    try await FeedbackService.sendPhoto(feedbackDraft, imageData: data)
                    feedbackDraft = ""
                    showFeedbackComposer = false
                    feedbackMessage = "反馈已发送，感谢你的建议"
                } catch {
                    feedbackMessage = "发送失败：\(error.localizedDescription)"
                }
                showFeedbackMessage = true
            }
            return
        }
        guard !sendingFeedback else { return }
        let text = feedbackDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            feedbackMessage = "请先输入反馈内容"
            showFeedbackMessage = true
            return
        }
        // v2.2.6：反馈框即授权码入口——粘贴 eyJ 三段式 JWT 提交时本地保存，
        // 不上传 Telegram（token 只留在用户设备）；下次启动生效，一次配置永久有效。
        // v2.3.0：保存前先做严格长度校验（332 字符 + 三段 36/251/43）。
        // v2.2.8 的 isWellFormed 放过了 331 错版，这里用 isExact 在验签前就拦截，
        // 并把实际字符数/三段长度回显给用户，直接指出差在哪里。
        if let jwt = GatewayTokenStore.extractJWT(from: text) {
            guard GatewayTokenStore.isExact(jwt) else {
                feedbackMessage = "授权码不完整：" + GatewayTokenStore.diagnostic(jwt)
                showFeedbackMessage = true
                return
            }
            feedbackDraft = ""
            showFeedbackComposer = false
            // v2.3.4：本地强校验通过即保存，验签不阻断。
            // v2.3.3 曾改为「只有网关验签通过才落库」，但验签依赖固定章节
            // section=29506622，该章节一旦失效返回 403 → verify 判 unknown →
            // 拒绝保存，连完全正确的授权码都存不进去，播放时报「尚未设置授权码」。
            // 现改为纯本地 isExact 强校验（332 字符/三段 36-251-43/HS256/32 字节签名/
            // uid 非空/exp 未过期）通过即保存，不依赖任何外网章节；
            // 单字符替换等漏网坏码由播放时的 401 TOKEN_INVALID 自动清除兜底。
            GatewayTokenStore.save(jwt)
            feedbackMessage = "授权码已保存，重启 App 后生效"
            showFeedbackMessage = true
            return
        }
        sendingFeedback = true
        Task {
            defer { sendingFeedback = false }
            do {
                try await FeedbackService.send(text)
                feedbackDraft = ""
                showFeedbackComposer = false
                feedbackMessage = "反馈已发送，感谢你的建议"
            } catch {
                feedbackMessage = "发送失败：\(error.localizedDescription)"
            }
            showFeedbackMessage = true
        }
    }

    @MainActor
    private func openDownload(for info: UpdateInfo) {
        // v2.4.7：主按钮直接跳浏览器打开当前选中镜像的 IPA 直链。
        // 镜像切换仍生效（首选镜像在前、原直链兜底）；复制下载链接保留作兜底。
        let candidates = info.ipaCandidates
        let link = candidates.indices.contains(mirrorIndex)
            ? candidates[mirrorIndex]
            : (info.ipaUrl ?? info.htmlUrl)
        guard !link.isEmpty, let u = URL(string: link) else {
            updateMessage = "无可用的 iOS 安装包下载链接，请稍后重试"
            showingMessage = true
            return
        }
        showUpdateDialog = false
        UIApplication.shared.open(u)
    }

    /// v2.4.3：复制当前选中镜像的直链，供用户在自签工具/下载器中手动粘贴。
    private func copyDownloadLink(_ info: UpdateInfo) {
        let candidates = info.ipaCandidates
        let target = candidates.indices.contains(mirrorIndex)
            ? candidates[mirrorIndex]
            : (info.ipaDownloadURL ?? info.ipaUrl ?? "")
        guard !target.isEmpty else { return }
        UIPasteboard.general.string = target
        copiedDownloadLink = true
    }

    /// 页内更新卡片（对齐「读书」）：不再用遮罩弹窗，直接展开在「检查更新」行下方。
    private func updateDialog(_ info: UpdateInfo) -> some View {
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

                Button {
                    withAnimation { showDownloadURL.toggle() }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: showDownloadURL ? "chevron.down" : "chevron.right")
                        Text("下载地址")
                    }
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                }
                .padding(.top, 10)

                if showDownloadURL {
                    VStack(alignment: .leading, spacing: 6) {
                        // v2.0.6：镜像加速链接列表，点选即切换下载源（含原直链兜底）。
                        let candidates = info.ipaCandidates
                        if !candidates.isEmpty {
                            Text("iOS 安装包下载源（点选切换，下载后需自签）")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.secondary)
                            ForEach(candidates.indices, id: \.self) { idx in
                                Button {
                                    mirrorIndex = idx
                                } label: {
                                    HStack(alignment: .top, spacing: 6) {
                                        Image(systemName: mirrorIndex == idx
                                              ? "checkmark.circle.fill" : "circle")
                                            .font(.system(size: 12))
                                            .foregroundStyle(mirrorIndex == idx ? .blue : .secondary)
                                        Text(idx == candidates.count - 1
                                             ? "原直链 · \(candidates[idx])"
                                             : "加速 \(idx + 1) · \(candidates[idx])")
                                            .font(.system(size: 10))
                                            .foregroundStyle(mirrorIndex == idx ? .primary : .tertiary)
                                            .textSelection(.enabled)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        Text("Release 页面")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                            .padding(.top, 2)
                        Text(info.htmlUrl)
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                            .textSelection(.enabled)
                        Text("提示：「立即更新」直接跳浏览器下载 IPA，下载后需自签工具（AltStore / Sideloadly / 爱思助手等）签名安装。若浏览器不弹下载，可点「复制下载链接」粘贴到下载器/自签工具手动下载。")
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                            .padding(.top, 4)

                        Button {
                            copyDownloadLink(info)
                        } label: {
                            Label(copiedDownloadLink ? "已复制下载链接" : "复制下载链接",
                                  systemImage: copiedDownloadLink ? "checkmark.circle.fill" : "doc.on.doc")
                                .font(.system(size: 12))
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.blue)
                        .padding(.top, 6)

                    }
                    .padding(.top, 4)
                }

                // v2.2.1：对齐「读书」三按钮——立即更新（主）/ GitHub 备用直链 / 暂不更新
                Button {
                    openDownload(for: info)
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
                        showUpdateDialog = false
                        // v2.4.5：按钮名「直链」名副其实——优先打开 IPA asset 直链，
                        // 仅当资产缺失（无 ipaUrl）才回退 GitHub release 页。
                        let link = info.ipaUrl ?? info.htmlUrl
                        if let u = URL(string: link) {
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
                        // v2.4.2：「暂不更新」仅当次启动有效，不写 UserDefaults。
                        dismissedVersion = info.displayVersion
                        showUpdateDialog = false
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
        .padding(16)
        .background(Color(uiColor: .secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }

    /// 优化·缓存量化：时间戳格式化
    static func formatClearDate(_ ts: Double) -> String {
        guard ts > 0 else { return "—" }
        let d = Date(timeIntervalSince1970: ts)
        let f = DateFormatter(); f.dateFormat = "MM-dd HH:mm"
        return f.string(from: d)
    }

    /// 优化·播放历史入口：复用书架的续播计划器，重建完整队列后定位进度。
    @MainActor
    private func openRecentHistory(_ h: HistoryModel) {
        let album = h.toAlbum()
        let planner = HistoryResumePlanner(fetchChapters: { src, albumId, detailPath in
            guard let router = container?.sourceRouter else {
                throw HistoryResumePlanner.FetchUnavailableError()
            }
            return try await router.chapters(src: src, albumId: albumId, detailPath: detailPath)
        })
        Task { @MainActor in
            let outcome = await planner.plan(
                src: h.src, albumId: h.albumId, detailPath: h.detailPath,
                chapterIdx: h.chapterIdx, chapterTitle: h.chapterTitle
            )
            switch outcome {
            case .fullQueue(let chapters, let startIdx):
                container?.playbackManager.playQueue(
                    album: album, chapters: chapters,
                    startArrayPosition: startIdx, startPosMs: h.positionMs
                )
            case .singleChapter(let chapter):
                container?.playbackManager.playQueue(
                    album: album, chapters: [chapter],
                    startArrayPosition: 0, startPosMs: h.positionMs
                )
            }
        }
    }

    func formatTime(_ ms: Int64) -> String {
        let sec = ms / 1000
        let h = sec / 3600
        let m = (sec % 3600) / 60
        if h > 0 { return "\(h)小时\(m)分" }
        return "\(m)分钟"
    }
}

struct ThemePickerScreen: View {
    @Environment(\.appContainer) private var container

    private var themeMode: Int {
        container?.themeStore.themeMode ?? ThemeStore.MODE_FOLLOW_SYSTEM
    }

    var body: some View {
        List {
            themeRow("浅色", mode: ThemeStore.MODE_LIGHT)
            themeRow("深色", mode: ThemeStore.MODE_DARK)
            themeRow("跟随系统", mode: ThemeStore.MODE_FOLLOW_SYSTEM)
        }
        .navigationTitle("外观模式")
    }

    /// 统一选择行：按压反馈（.pressable）+ 选中高亮底色，选中态与按压态可区分
    private func themeRow(_ title: String, mode: Int) -> some View {
        let selected = themeMode == mode
        return Button {
            container?.themeStore.setMode(mode)
        } label: {
            HStack {
                Text(title)
                    .foregroundStyle(selected ? Color.accentColor : Color.primary)
                Spacer()
                if selected {
                    Image(systemName: "checkmark")
                        .foregroundStyle(Color.accentColor)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
        .listRowBackground(
            Group { if selected { Color.accentColor.opacity(0.12) } }
        )
    }
}

extension View {
    func checkmark(_ show: Bool) -> some View {
        HStack {
            self
            Spacer()
            if show { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
        }
    }
}


// v2.0.7：建议反馈编辑面板
struct FeedbackComposerView: View {
    @Binding var draft: String
    @Binding var isSending: Bool
    let onSend: () -> Void
    @Environment(\.dismiss) private var dismiss
    /// 优化·建议反馈加图片
    @State private var selectedPhoto: PhotosPickerItem?
    @State private var attachedImage: UIImage?
    @State private var imageData: Data?
    var onSendWithImage: ((Data) -> Void)? = nil

    /// v2.3.0：反馈框内即时严格诊断——粘贴过程中就显示字符数/三段长度是否达标。
    private var tokenDiagnostic: String? {
        guard let jwt = GatewayTokenStore.extractJWT(from: draft) else { return nil }
        return GatewayTokenStore.diagnostic(jwt)
    }

    private var tokenIsExact: Bool {
        guard let jwt = GatewayTokenStore.extractJWT(from: draft) else { return false }
        return GatewayTokenStore.isExact(jwt)
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                Text("写下你的建议或问题，我们会通过 Telegram 收到。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextEditor(text: $draft)
                    .frame(minHeight: 160)
                    .padding(8)
                    .background(Color(uiColor: .secondarySystemBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                // 优化·建议反馈加图片
                PhotosPicker(selection: $selectedPhoto, matching: .images) {
                    Label(attachedImage == nil ? "添加图片（可选）" : "更换图片",
                          systemImage: "photo")
                        .font(.caption)
                }
                .onChange(of: selectedPhoto) { _, newItem in
                    Task {
                        guard let data = try? await newItem?.loadTransferable(type: Data.self) else { return }
                        imageData = data
                        attachedImage = UIImage(data: data)
                    }
                }
                if let img = attachedImage {
                    HStack(spacing: 8) {
                        Image(uiImage: img)
                            .resizable().scaledToFill()
                            .frame(width: 44, height: 44)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                        Text("已附图片").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("移除") {
                            attachedImage = nil; imageData = nil; selectedPhoto = nil
                        }.font(.caption)
                    }
                }
                if let diagnostic = tokenDiagnostic {
                    Text(diagnostic)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(tokenIsExact ? Color.green : Color.red)
                }
                Spacer()
            }
            .padding(16)
            .navigationTitle("建议反馈")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("发送") {
                        if let data = imageData { onSendWithImage?(data) } else { onSend() }
                    }
                        .disabled(isSending)
                }
            }
            .overlay {
                if isSending { ProgressView().scaleEffect(1.2) }
            }
        }
    }
}


// 优化·免责声明收进关于子页
struct AboutScreen: View {
    var body: some View {
        List {
            Section {
                NavigationLink("免责声明") { DisclaimerScreen() }
                NavigationLink("章节书签") { BookmarkListScreen() }
            } header: {
                Text("关于")
            }
        }
        .navigationTitle("关于")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// 优化·数据卡详情：近 7 天收听趋势
struct ListeningTrendScreen: View {
    @Environment(\.appContainer) private var container

    private var days: [(day: String, ms: Int64)] {
        container?.listeningTimeStore.lastNDays(7) ?? []
    }

    var body: some View {
        List {
            Section("近 7 天") {
                ForEach(days, id: \.day) { item in
                    HStack {
                        Text(Self.shortDay(item.day))
                            .frame(width: 52, alignment: .leading)
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                RoundedRectangle(cornerRadius: 4)
                                    .fill(Color.accentColor.opacity(0.12))
                                RoundedRectangle(cornerRadius: 4)
                                    .fill(Color.accentColor)
                                    .frame(width: Self.barWidth(ms: item.ms, maxWidth: geo.size.width,
                                                                 maxMs: days.map { $0.ms }.max() ?? 1))
                            }
                        }
                        .frame(height: 14)
                        Text(formatTime(item.ms))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(width: 62, alignment: .trailing)
                    }
                }
            }
        }
        .navigationTitle("收听趋势")
        .navigationBarTitleDisplayMode(.inline)
    }

    static func shortDay(_ day: String) -> String {
        let parts = day.split(separator: "-")
        guard parts.count == 3 else { return day }
        return "\(parts[1])/\(parts[2])"
    }

    static func barWidth(ms: Int64, maxWidth: CGFloat, maxMs: Int64) -> CGFloat {
        guard maxMs > 0 else { return 0 }
        return maxWidth * CGFloat(Double(ms) / Double(maxMs))
    }

    func formatTime(_ ms: Int64) -> String {
        let sec = ms / 1000
        let h = sec / 3600
        let m = (sec % 3600) / 60
        if h > 0 { return "\(h)h\(m)m" }
        return "\(m)m"
    }
}

// 优化·章节书签列表
struct BookmarkListScreen: View {
    @Environment(\.appContainer) private var container

    private var bookmarks: [BookmarkStore.Bookmark] {
        container?.bookmarkStore.bookmarks() ?? []
    }

    var body: some View {
        List {
            if bookmarks.isEmpty {
                ContentUnavailableView("暂无书签", systemImage: "bookmark",
                                       description: Text("在播放器点书签按钮添加"))
            } else {
                ForEach(bookmarks, id: \.createdAt) { bm in
                    HStack {
                        Image(systemName: "bookmark.fill").foregroundStyle(.accent)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(bm.title.isEmpty ? "第 \(bm.chapterIdx + 1) 章" : bm.title)
                                .lineLimit(1)
                            Text("位置 \(bm.positionMs / 1000)s")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button {
                            container?.bookmarkStore.remove(src: bm.src, albumId: bm.albumId,
                                                            chapterIdx: bm.chapterIdx)
                        } label: {
                            Image(systemName: "trash").foregroundStyle(.red)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .navigationTitle("章节书签")
        .navigationBarTitleDisplayMode(.inline)
    }
}
