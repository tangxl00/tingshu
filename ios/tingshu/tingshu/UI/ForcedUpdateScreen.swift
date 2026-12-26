import SwiftUI

/// 两种更新状态共用文字颜色、主按钮和备用操作，夜间背景跟随应用主题。
struct UpdatePromptStyle {
    let scheme: ColorScheme
    static let blue = Color(red: 36 / 255, green: 89 / 255, blue: 197 / 255)
    var link: Color {
        scheme == .dark ? Color(red: 0.52, green: 0.72, blue: 1) : Self.blue
    }
    var title: Color {
        scheme == .dark ? .primary : Color(red: 21 / 255, green: 45 / 255, blue: 72 / 255)
    }
    var detail: Color {
        scheme == .dark ? Color(uiColor: .secondaryLabel) : Color(red: 83 / 255, green: 105 / 255, blue: 129 / 255)
    }
}

struct UpdatePrimaryLabel: View {
    var body: some View {
        Text("立即更新")
            .font(.headline)
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, minHeight: 51)
            .background(UpdatePromptStyle.blue, in: RoundedRectangle(cornerRadius: 12))
            .contentShape(Rectangle())
    }
}

struct ForcedUpdateScreen: View {
    let update: ForcedUpdate
    let gate: UpdateGate
    @Environment(\.scenePhase) private var phase
    @Environment(\.colorScheme) private var scheme
    @Environment(\.appContainer) private var container
    private var style: UpdatePromptStyle { UpdatePromptStyle(scheme: scheme) }

    private var icon: String {
        let mode = container?.appIconStore.iconMode ?? 0
        return AppIconStore.options[AppIconStore.clamp(mode)].thumbName
    }

    private var summary: some View {
        VStack(spacing: 0) {
            Image(icon)
                .resizable()
                .scaledToFit()
                .frame(width: 62, height: 62)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .accessibilityHidden(true)
            Text("需要更新才能继续使用")
                .font(.title2.bold())
                .foregroundStyle(style.title)
                .accessibilityAddTraits(.isHeader)
                .padding(.top, 24)
            Text("当前版本 \(UpdateInfo.currentVersion)      新版本 \(update.version)")
                .monospacedDigit()
                .padding(.top, 22)
            Text("新版本已发布满 3 天，请更新后继续使用。")
                .padding(.top, 18)
            Text("iOS 下载后仍需签名安装。")
                .padding(.top, 12)
        }
        .font(.subheadline)
        .foregroundStyle(style.detail)
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var actions: some View {
        VStack(spacing: 0) {
            Link(destination: update.primaryURL) { UpdatePrimaryLabel() }
                .accessibilityIdentifier("forcedUpdate.download")
                .padding(.bottom, 8)
            Link(destination: update.directURL) {
                Text("备用下载")
                    .foregroundStyle(style.link)
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .contentShape(Rectangle())
            }
            Button {
                Task { await gate.refresh() }
            } label: {
                Text(gate.checking ? "正在检查…" : "重新检查")
                    .foregroundStyle(style.detail)
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .contentShape(Rectangle())
            }
            .accessibilityIdentifier("forcedUpdate.retry")
            .disabled(gate.checking)
        }
        .buttonStyle(.plain)
        .font(.callout)
        .padding(.horizontal, 7)
    }

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(spacing: 34) {
                    summary
                    actions
                }
                .frame(maxWidth: 420)
                .padding(.horizontal, 20)
                .padding(.vertical, 24)
                .frame(maxWidth: .infinity, minHeight: proxy.size.height)
            }
            .background(Color(uiColor: .systemBackground).ignoresSafeArea())
        }
        // 即使一直停在更新页，也应定期确认策略仍有效。退后台或离开页面取消。
        .task(id: phase) {
            guard phase == .active else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(600)) } catch { return }
                await gate.refresh()
            }
        }
    }
}

#if DEBUG
#Preview("强制更新") {
    ForcedUpdateScreen(
        update: ForcedUpdate(version: "2.7.5", minimum: "2.7.5",
                             directURL: URL(string: "https://example.invalid/update.ipa")!, remaining: 0),
        gate: UpdateGate { _ in throw URLError(.notConnectedToInternet) }
    )
}
#endif
