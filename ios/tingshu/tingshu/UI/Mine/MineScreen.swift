import SwiftUI
import UIKit

struct MineScreen: View {
    @Environment(\.appContainer) private var container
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
    // v2.4.3：App 内下载 IPA + 系统分享到文件 App，绕开 Safari 不弹下载提示。
    @StateObject private var ipaDownloader = IPADownloadManager()
    @State private var shareFileURL: URL?
    @State private var showIPAShare = false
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

    /// v2.4.3：下载中禁重复点击（避免多任务并发下载）。
    private var ipaIsDownloading: Bool {
        if case .downloading = ipaDownloader.phase { return true }
        return false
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
                Section("听书数据") {
                    HStack {
                        Label("总时长", systemImage: "headphones")
                        Spacer()
                        Text(formatTime(container?.listeningTimeStore.totalMs ?? 0))
                            .foregroundStyle(.secondary)
                    }
                    HStack {
                        Label("今日时长", systemImage: "clock")
                        Spacer()
                        Text(formatTime(container?.listeningTimeStore.todayMs ?? 0))
                            .foregroundStyle(.secondary)
                    }
                    // v2.0.10：连续听书天数
                    HStack {
                        Label("连续听书", systemImage: "flame")
                        Spacer()
                        Text("\(container?.listeningTimeStore.streakDays ?? 0) 天")
                            .foregroundStyle(.secondary)
                    }
                }

                Section("外观") {
                    NavigationLink("外观模式") {
                        ThemePickerScreen()
                    }
                }

                Section("音源") {
                    NavigationLink("音源管理") {
                        SourceManageScreen()
                    }
                }

                // v2.3.0：撤销 v2.2.9 独立授权码入口——授权码回归「建议反馈」粘贴。

                // v2.0.5：缓存清理（音源与版本之间）
                Section("缓存") {
                    Button {
                        showClearCacheConfirm = true
                    } label: {
                        HStack {
                            Label("清理缓存", systemImage: "trash.circle")
                            Spacer()
                            Text("当前 \(CacheCleaner.format(cacheBytes))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .buttonStyle(.pressable)
                }

                // v2.0.7：建议反馈入口
                Section("反馈") {
                    Button {
                        showFeedbackComposer = true
                    } label: {
                        HStack {
                            Label("建议反馈", systemImage: "envelope")
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                        }
                        // v2.2.8：Spacer 透明区默认不参与命中检测——点文字右侧空白无反应。
                        // contentShape(Rectangle()) 让整行成为可点热区。
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.pressable)
                }

                Section("版本") {
                    Button {
                        Task { await checkUpdate() }
                    } label: {
                        HStack {
                            Label(checkingUpdate ? "正在检查…" : "检查更新", systemImage: "arrow.triangle.2.circlepath")
                            // v2.0.13：有更新时常驻提示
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
                                Text("当前 v\(UpdateInfo.currentVersion) · 中转加速，GitHub 归档")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .buttonStyle(.pressable)
                    .disabled(checkingUpdate)

                    // 自动检测 / 手动检查共用同一张页内卡片（对齐「读书」样式）：
                    // 不再用遮罩弹窗，展开后就在「检查更新」行下方，可直接看到日志与三按钮。
                    if showUpdateDialog, let info = updateInfo {
                        updateDialog(info)
                            .listRowInsets(EdgeInsets(top: 12, leading: 12, bottom: 12, trailing: 12))
                            .listRowBackground(Color.clear)
                    }
                }

                Section("免责声明") {
                    NavigationLink("免责声明") {
                        DisclaimerScreen()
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
                                 onSend: { submitFeedback() })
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
                cacheMessage = "已清理 \(CacheCleaner.format(freed)) 缓存"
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
        // v2.4.3：下载完成后弹系统分享面板，把 IPA 交到「文件」App / 自签工具。
        .sheet(isPresented: $showIPAShare) {
            if let fileURL = shareFileURL {
                IPAShareSheet(fileURL: fileURL)
            }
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
    private func submitFeedback() {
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
        // v2.4.3：不再跳 Safari（iOS Safari 对 IPA octet-stream 不弹下载提示）。
        // App 内逐个尝试镜像候选下载，成功后弹系统分享面板存到「文件」App。
        // 守卫保留 info.ipaCandidates / mirrorIndex：镜像失效仍可手动切换。
        let candidates = IPADownloadManager.reorder(info.ipaCandidates, preferred: mirrorIndex)
        if candidates.isEmpty {
            updateMessage = "无可用的 iOS 安装包下载链接，请稍后重试"
            showingMessage = true
            return
        }
        showUpdateDialog = false
        Task {
            await ipaDownloader.download(candidates: candidates, version: info.displayVersion)
            if case .ready(let fileURL) = ipaDownloader.phase {
                shareFileURL = fileURL
                showIPAShare = true
            }
        }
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
                        Text("提示：v2.4.3 起点「立即更新」会在 App 内下载，完成后弹出分享面板，选「存储到文件」保存，再用自签工具（AltStore / Sideloadly / 爱思助手等）签名安装。若下载失败，可点「复制下载链接」粘贴到下载器/自签工具手动下载。")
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

                        if case .failed(let message) = ipaDownloader.phase {
                            Text(message)
                                .font(.system(size: 11))
                                .foregroundStyle(.red)
                                .padding(.top, 4)
                        }
                    }
                    .padding(.top, 4)
                }

                // v2.2.1：对齐「读书」三按钮——立即更新（主）/ GitHub 备用直链 / 暂不更新
                Button {
                    openDownload(for: info)
                } label: {
                    HStack(spacing: 8) {
                        if ipaIsDownloading {
                            ProgressView()
                                .tint(Color(uiColor: .systemBackground))
                        }
                        if case .downloading(let cur, let total) = ipaDownloader.phase {
                            Text("下载中 \(cur)/\(total) · v\(info.displayVersion)")
                        } else {
                            Text(info.ipaUrl == nil
                                 ? "前往下载 · v\(info.displayVersion)"
                                 : "立即更新 · v\(info.displayVersion)")
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(Color.primary)
                    .foregroundStyle(Color(uiColor: .systemBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                }
                .disabled(ipaIsDownloading)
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
                    Button("发送") { onSend() }
                        .disabled(isSending)
                }
            }
            .overlay {
                if isSending { ProgressView().scaleEffect(1.2) }
            }
        }
    }
}
