import Foundation

/// 开屏 3 秒期间的后台预加载（与 Android LaunchSplash 同构）。
///
/// 原则：
/// - 全部失败静默，不阻塞进入主界面；
/// - 复用既有 SourceRouter，不新增网络出口；
/// - 更新检测不在这里重复发起——ContentView `.task` 里的冷启动自检与开屏并行执行
///   （守卫 Build79/81/83/87 锁定该路径），结果仍由「我的」页红点/卡片呈现；
/// - 章节信息由 PlaybackManager.restoreLastSession 与悦听详情预取承担，
///   这里不再重复拉取，避免冷启动请求放大。
@MainActor
enum LaunchPreloader {

    /// 并发预热两源发现页第一页（听友FM / 悦听；teller 喜马入口已移除）。
    static func run(container: AppContainer) async {
        async let a: Void = warm(container, SourceRegistry.TINGYOU, "recommend")
        async let b: Void = warm(container, SourceRegistry.YTYSXS, "yanqing")
        // v2.4.1：每日一次拉取悦听远程索引（新书无需等发版，失败静默回退随包）。
        async let d: Void = YtysxsIndexUpdater.refreshIfNeeded()
        _ = await (a, b, d)
    }

    private static func warm(_ container: AppContainer,
                             _ source: String,
                             _ category: String) async {
        _ = try? await container.sourceRouter.discoverCategory(
            src: source, categoryId: category, page: 1)
    }
}
