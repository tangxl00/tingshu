import SwiftUI

/// 开屏动态封面（与 Android LaunchSplash 同构）。
/// v2.4.5：每次启动从六种形式随机选一——
/// 0 呼吸 Logo / 1 音波律动 / 2 涟漪扩散 / 3 旋转唱片 / 4 音符浮动 / 5 流光渐变。
/// 预热完成即可提前进入主界面：最小展示 0.8s（16 tick），预热未完成最多等 3s 兜底（60 tick）。
/// 期间 ContentView 并行跑 LaunchPreloader；动画独立计时，预加载失败/超时都不延长开屏。
struct SplashView: View {
    let onDone: () -> Void
    /// 预热是否结束（Binding 引用语义，可读到最新值）。true 且已过最小展示即可提前进主页。
    @Binding var isReady: Bool

    @State private var progress: Double = 0
    @State private var step = 0
    /// 六种形式随机：@State 初值在视图创建时取一次，整个开屏周期固定。
    @State private var variant = Int.random(in: 0..<6)
    private static let steps = ["正在准备书架", "正在整理音源", "正在检查更新", "即将开始"]
    /// 音波柱数量与相位：用 tick 驱动正弦起伏，无需额外动画定时器。
    private static let barCount = 5
    private static let barPhase: [Double] = [0, 0.7, 1.4, 2.1, 2.8]

    /// 柱高：中间高、两侧低；叠加 progress 正弦起伏（progress 有 60 个 tick，动画平滑）。
    private func barHeight(_ idx: Int) -> CGFloat {
        let edge = 1.0 - abs(Double(idx) - Double(Self.barCount - 1) / 2.0) / Double(Self.barCount)
        let wave = (sin(progress * 18 + Self.barPhase[idx]) + 1) / 2
        return CGFloat(12 + edge * 20 + wave * 16)
    }
    /// 50ms × 16 = 0.8s 最小展示，避免预热瞬间完成导致开屏一闪而过。
    private static let minTicks = 16
    /// 50ms × 60 = 3s 兜底，预热失败/超时也不阻塞进入主界面。
    private static let totalTicks = 60

    /// 六种开屏形式，统一由 progress 驱动，不额外起定时器。
    @ViewBuilder
    private var splashArt: some View {
        switch variant {
        case 0:
            // 呼吸 Logo：光晕 + 书本图标同步缩放。
            ZStack {
                Circle()
                    .fill(Color.accentColor.opacity(0.12))
                    .frame(width: 88, height: 88)
                    .scaleEffect(1 + (sin(progress * 18) + 1) * 0.06)
                Image(systemName: "book.fill")
                    .font(.system(size: 34, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .scaleEffect(1 + (sin(progress * 18) + 1) * 0.05)
            }
        case 1:
            // 音波律动：5 根柱按 tick 正弦起伏，中间柱最高。
            HStack(alignment: .center, spacing: 6) {
                ForEach(0..<Self.barCount, id: \.self) { idx in
                    Capsule()
                        .fill(Color.accentColor)
                        .frame(width: 6, height: barHeight(idx))
                        .animation(.easeInOut(duration: 0.12), value: progress)
                }
            }
        case 2:
            // 涟漪扩散：三圈同心波纹从中心扩散淡出，像声音向外传播。
            ZStack {
                ForEach(0..<3, id: \.self) { idx in
                    Circle()
                        .stroke(Color.accentColor, lineWidth: 2)
                        .frame(width: 44, height: 44)
                        .scaleEffect(1 + CGFloat(idx) * 0.45
                                     + CGFloat((sin(progress * 18 + Double(idx)) + 1) / 2) * 0.3)
                        .opacity(0.75 - Double(idx) * 0.18)
                }
                Circle()
                    .fill(Color.accentColor)
                    .frame(width: 12, height: 12)
            }
        case 3:
            // 旋转唱片：黑胶盘随 tick 匀速旋转，中心为主色圆标。
            ZStack {
                Circle()
                    .fill(Color.accentColor.opacity(0.15))
                    .frame(width: 64, height: 64)
                Circle()
                    .stroke(Color.accentColor.opacity(0.6), lineWidth: 1)
                    .frame(width: 50, height: 50)
                Circle()
                    .fill(Color.accentColor)
                    .frame(width: 20, height: 20)
                Text("听书")
                    .font(.system(size: 7, weight: .bold))
                    .foregroundStyle(.background)
            }
            .rotationEffect(.degrees(progress * 1440))
        case 4:
            // 音符浮动：三个音符上下错落浮动。
            HStack(spacing: 10) {
                ForEach(0..<3, id: \.self) { idx in
                    Image(systemName: "music.note")
                        .font(.system(size: idx == 1 ? 28 : 20, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                        .offset(y: CGFloat(sin(progress * 18 + Double(idx) * 1.5) * 8))
                }
            }
        default:
            // 流光渐变：渐变色带随 tick 缓慢流转，中心显示「听书」。
            RoundedRectangle(cornerRadius: 8)
                .fill(
                    LinearGradient(
                        colors: [Color.accentColor.opacity(0.2), Color.accentColor,
                                 Color.accentColor.opacity(0.2)],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
                .frame(width: 84, height: 44)
                .overlay(
                    Text("听书")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.primary)
                )
                .hueRotation(.degrees(sin(progress * 18) * 30))
        }
    }

    var body: some View {
        ZStack {
            Color(uiColor: .systemBackground).ignoresSafeArea()

            VStack(spacing: 24) {
                VStack(spacing: 16) {
                    splashArt
                        .frame(height: 56)
                        .accessibilityIdentifier("splash_logo")

                    Text("听书")
                        .font(.system(size: 26, weight: .semibold))
                        .foregroundStyle(.primary)
                }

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
