import SwiftUI

/// 开屏动态封面（3 秒，与 Android LaunchSplash 同构）。
/// 期间 ContentView 并行跑 LaunchPreloader；动画独立计时，预加载失败/超时都不延长开屏。
struct SplashView: View {
    let onDone: () -> Void

    @State private var progress: Double = 0
    @State private var step = 0
    private static let steps = ["正在准备书架", "正在整理音源", "正在检查更新", "即将开始"]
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
                try? await Task.sleep(nanoseconds: 50_000_000) // 50ms × 60 = 3s
                if Task.isCancelled { return }
                let value = Double(tick) / Double(Self.totalTicks)
                let currentStep = min(tick * Self.steps.count / Self.totalTicks,
                                      Self.steps.count - 1)
                await MainActor.run {
                    progress = value
                    step = currentStep
                }
            }
            await MainActor.run { onDone() }
        }
    }
}
