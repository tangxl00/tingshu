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
    // v2.0.6：下载镜像选择（0 = 首选镜像，最后一个 = 原直链）
    @State private var mirrorIndex = 0
    @State private var showingMessage = false
    @State private var updateMessage = ""
    // v2.2.1：对齐「读书」——暂不更新记忆（同版本不再弹出）
    @AppStorage("updateDismissedVersion") private var dismissedVersion = ""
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

                // v2.2.9：独立授权码入口——直接在专用页输入/粘贴，即时显示识别长度与结构校验。
                Section("授权") {
                    NavigationLink("授权码") {
                        GatewayTokenScreen()
                    }
                }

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
            .onAppear { cacheBytes = CacheCleaner.cacheSizeBytes() }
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
        .overlay {
            if let info = updateInfo, showUpdateDialog {
                updateDialog(info)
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
                // v2.2.1：对齐「读书」——「暂不更新」记忆，同版本不再自动弹窗
                showDownloadURL = false
                showUpdateDialog = dismissedVersion != info.displayVersion
                if !showUpdateDialog {
                    updateMessage = "已暂不更新 v\(info.displayVersion)，可点此重新查看"
                    showingMessage = true
                }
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
        // v2.2.8：保存前即时验签——先做结构校验，再打网关第一跳；
        // 401/结构错 → 不保存、明确提示重贴；网络不可达 → 结构通过则仍保存。
        if let jwt = GatewayTokenStore.extractJWT(from: text) {
            feedbackDraft = ""
            showFeedbackComposer = false
            sendingFeedback = true
            // MineScreen 是 struct（SwiftUI View），不能 weak 捕获；@State 为引用语义包装，
            // 直接捕获 self 即可正确回写，且闭包一次性执行无循环引用风险。
            Task { @MainActor in
                defer { self.sendingFeedback = false }
                let result = await WuyuGateway().verify(token: jwt)
                switch result {
                case .invalid:
                    self.feedbackMessage = "授权码无效：请重新复制完整的 332 字符授权码，不要遗漏字符"
                case .authNotSent:
                    self.feedbackMessage = "授权码未能送达验证服务器，请检查网络后重新提交"
                case .valid:
                    GatewayTokenStore.save(jwt)
                    self.feedbackMessage = "授权码已保存，重启 App 后生效"
                case .unknown:
                    // 网络不可达时不阻断配置：结构校验已过则保存，提示需联网复核
                    if GatewayTokenStore.isWellFormed(jwt) {
                        GatewayTokenStore.save(jwt)
                        self.feedbackMessage = "授权码已保存，重启 App 后生效（当前无法联网验签，若播放提示过期请重新粘贴）"
                    } else {
                        self.feedbackMessage = "授权码格式不完整，请重新复制完整的 332 字符授权码"
                    }
                }
                self.showFeedbackMessage = true
            }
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
        showUpdateDialog = false
        // v2.0.6：优先跳镜像加速链接（浏览器下载后自签）；镜像失效可在地址区切换原直链。
        let candidates = info.ipaCandidates
        let target = candidates.indices.contains(mirrorIndex)
            ? candidates[mirrorIndex]
            : (info.ipaDownloadURL ?? info.ipaUrl ?? info.htmlUrl)
        guard let url = URL(string: target) else { return }
        UIApplication.shared.open(url)
    }

    private func updateDialog(_ info: UpdateInfo) -> some View {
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
                        Text("提示：iOS 安装包未签名，下载后请用自签工具（AltStore / Sideloadly / 爱思助手等）签名安装，或用个人开发者证书重签名。某镜像下载失败时，可在上方切换到其它镜像或原直链。")
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                            .padding(.top, 4)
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
                        // v2.2.1：「暂不更新」——记住版本，同版本不再自动弹窗
                        dismissedVersion = info.displayVersion
                        showUpdateDialog = false
                        updateMessage = "已暂不更新 v\(info.displayVersion)"
                        showingMessage = true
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
        .zIndex(100)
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

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                Text("写下你的建议或问题，我们会通过 Telegram 收到。\n也可在此粘贴授权码（eyJ…），提交后本地保存，重启 App 生效。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextEditor(text: $draft)
                    .frame(minHeight: 180)
                    .padding(8)
                    .background(Color(uiColor: .secondarySystemBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 12))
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

// v2.2.9：独立授权码入口——粘贴后即时显示长度/三段结构/uid 尾号，
// 保存前仍走结构校验 + 网关第一跳验签；一次保存长期生效。
struct GatewayTokenScreen: View {
    @State private var draft = ""
    @State private var savedToken: String? = GatewayTokenStore.token
    @State private var saving = false
    @State private var message = ""
    @State private var showMessage = false

    private var extractedJWT: String? {
        GatewayTokenStore.extractJWT(from: draft)
    }

    private var uidSuffix: String? {
        guard let jwt = extractedJWT else { return nil }
        let parts = jwt.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        var t = String(parts[1]).replacingOccurrences(of: "-", with: "+")
        t = t.replacingOccurrences(of: "_", with: "/")
        let pad = (4 - t.count % 4) % 4
        guard let data = Data(base64Encoded: t + String(repeating: "=", count: pad)),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let uid = obj["uid"] as? String, !uid.isEmpty else { return nil }
        return String(uid.suffix(4))
    }

    private var tokenStatus: String {
        guard let jwt = extractedJWT else {
            return draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "粘贴或输入以 eyJ 开头的授权码"
                : "未识别到授权码：需 eyJ 开头的三段式文本"
        }
        let parts = jwt.split(separator: ".", omittingEmptySubsequences: false)
        let shape = parts.map { "\($0.count)" }.joined(separator: "/")
        let uid = uidSuffix.map { " · uid 尾号 \($0)" } ?? ""
        if GatewayTokenStore.isWellFormed(jwt) {
            return "已识别 \(jwt.count) 字符 · 三段 \(shape)\(uid) · 结构有效"
        }
        return "已识别 \(jwt.count) 字符 · 三段 \(shape) · 结构不完整（完整授权码为 332 字符）"
    }

    private var statusIsValid: Bool {
        guard let jwt = extractedJWT else { return false }
        return GatewayTokenStore.isWellFormed(jwt)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("当前状态") {
                    if let token = savedToken {
                        Text("已保存 · 尾号 \(String(token.suffix(8)))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Button("清除授权码", role: .destructive) { clearToken() }
                    } else {
                        Text("尚未保存授权码")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Section("输入授权码") {
                    TextEditor(text: $draft)
                        .frame(minHeight: 120)
                        .font(.system(.caption, design: .monospaced))
                        .autocapitalization(.none)
                        .autocorrectionDisabled(true)
                        .textSelection(.enabled)
                    Text(tokenStatus)
                        .font(.caption)
                        .foregroundStyle(statusIsValid ? Color.accentColor : .secondary)
                }
            }
            .navigationTitle("授权码")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        Task { await saveToken() }
                    }
                    .disabled(saving || extractedJWT == nil)
                }
            }
            .alert("授权码", isPresented: $showMessage) {
                Button("好", role: .cancel) {}
            } message: {
                Text(message)
            }
            .overlay {
                if saving { ProgressView().scaleEffect(1.2) }
            }
        }
    }

    @MainActor
    private func saveToken() async {
        guard !saving, let jwt = extractedJWT else { return }
        saving = true
        defer { saving = false }
        let result = await WuyuGateway().verify(token: jwt)
        switch result {
        case .valid:
            GatewayTokenStore.save(jwt)
            savedToken = GatewayTokenStore.token
            message = "授权码已保存，重启 App 后生效"
        case .authNotSent:
            message = "授权码未能送达验证服务器，请检查网络后重新保存"
        case .invalid:
            message = "授权码无效：请重新复制完整的 332 字符授权码，不要遗漏字符"
        case .unknown:
            if GatewayTokenStore.isWellFormed(jwt) {
                GatewayTokenStore.save(jwt)
                savedToken = GatewayTokenStore.token
                message = "授权码已保存，重启 App 后生效（当前无法联网验签）"
            } else {
                message = "授权码格式不完整，请重新复制完整的 332 字符授权码"
            }
        }
        showMessage = true
    }

    private func clearToken() {
        GatewayTokenStore.clear()
        savedToken = nil
        draft = ""
        message = "授权码已清除"
        showMessage = true
    }
}
