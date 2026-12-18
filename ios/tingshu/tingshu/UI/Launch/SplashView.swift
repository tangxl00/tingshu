import SwiftUI

/// 开屏动态封面（与 Android LaunchSplash 同构）。
/// 预热完成即可提前进入主界面：最小展示 0.8s（16 tick），预热未完成最多等 3s 兜底（60 tick）。
/// 期间 ContentView 并行跑 LaunchPreloader；动画独立计时，预加载失败/超时都不延长开屏。
struct SplashView: View {
    let onDone: () -> Void
    /// 预热是否结束（Binding 引用语义，可读到最新值）。true 且已过最小展示即可提前进主页。
    @Binding var isReady: Bool

    @State private var progress: Double = 0
    @State private var step = 0
    private static let steps = ["正在准备书架", "正在整理音源", "正在检查更新", "即将开始"]
    /// 50ms × 16 = 0.8s 最小展示，避免预热瞬间完成导致开屏一闪而过。
    private static let minTicks = 16
    /// 50ms × 60 = 3s 兜底，预热失败/超时也不阻塞进入主界面。
    private static let totalTicks = 60

    var body: some View {
        ZStack {
            Color(uiColor: .systemBackground).ignoresSafeArea()

            VStack(spacing: 24) {
                ZStack {
                    Circle()
                        .stroke(Color.accentColor.opacity(0.25), lineWidth: 4)
                        .frame(width: 96, height: 96)
                    Circle()
                        .trim(from: 0, to: 0.75)
                        .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                        .frame(width: 96, height: 96)
                        .rotationEffect(.degrees(progress * 1080))
                    Text("听书")
                        .font(.system(size: 26, weight: .semibold))
                        .foregroundStyle(.primary)
                }
                .accessibilityIdentifier("splash_logo")

                ProgressView(value: progress)
                    .progressViewStyle(.linear)
                    .frame(width: 180)

                Text(Self.steps[min(step, Self.steps.count - 1)])
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("splash_step")
            }
        }
        .task {
            for tick in 1...Self.totalTicks {
                try? await Task.sleep(nanoseconds: 50_000_000) // 50ms
                if Task.isCancelled { return }
                let value = Double(tick) / Double(Self.totalTicks)
                let currentStep = min(tick * Self.steps.count / Self.totalTicks,
                                      Self.steps.count - 1)
                await MainActor.run {
                    progress = value
                    step = currentStep
                }
                // 预热完成且已过最小展示 → 提前结束；否则等到 3s 兜底。
                if tick >= Self.minTicks, isReady {
                    await MainActor.run { onDone() }
                    return
                }
            }
            await MainActor.run { onDone() }
        }
    }
}
