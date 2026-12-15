import XCTest
@testable import tingshu

/// v2.1.2 守卫：冷启动听友FM 首次加载偶发失败修复（双端对称）。
/// - iOS：DiscoverViewModel 暂存目标 + 连接级瞬时故障应用层重试；Screen 失败态触发重载
/// - Android：TingYouApi 连接级重试；discover_screen 首屏失败自动重试
/// - 版本号 2.1.2 / build 80 / Android build 29
final class Build80FeatureTests: XCTestCase {

    // MARK: - iOS 源码守卫

    func testIOSViewModelQueuesWhenRepoNotReady() throws {
        let src = try Self.source("tingshu/UI/Discover/DiscoverViewModel.swift")
        XCTAssertTrue(src.contains("private var pendingTarget: LoadTarget?"),
                      "repo 未注入时须暂存目标，不能静默丢弃")
        XCTAssertTrue(src.contains("guard let repo else {\n            pendingTarget = target"),
                      "load() 在 repo 未就绪时须写入 pendingTarget")
        XCTAssertTrue(src.contains("if let queued = pendingTarget"),
                      "注入后须补跑暂存目标")
    }

    func testIOSViewModelRetriesTransientFailureOnce() throws {
        let src = try Self.source("tingshu/UI/Discover/DiscoverViewModel.swift")
        XCTAssertTrue(src.contains("isTransientLoadFailure"),
                      "须按连接级故障判定是否重试")
        XCTAssertTrue(src.contains("ConnectionRetryExhaustedError"),
                      "传输层重试耗尽错误须纳入应用层重试")
        XCTAssertTrue(src.contains("Task.sleep(nanoseconds: 600_000_000)"),
                      "重试前须退避 0.6s")
        // 业务错误不得重试：describe 保留 unsupportedURL 分支即证明错误仍上报 UI
        XCTAssertTrue(src.contains("loadError = Self.describe(error)"),
                      "重试仍失败须上报 loadError")
    }

    func testIOSScreenRetryOnFailedState() throws {
        let src = try Self.source("tingshu/UI/Discover/DiscoverScreen.swift")
        XCTAssertTrue(src.contains("if viewModel.albums.isEmpty || viewModel.loadError != nil"),
                      "缓存非空但上次失败时仍须触发首屏加载")
    }

    // MARK: - Android 源码守卫（双端对称）

    func testAndroidTingYouApiHasConnectionRetry() throws {
        let src = try Self.source("../../android_app/lib/ios_style/tingyou_api.dart")
        XCTAssertTrue(src.contains("_requestWithRetry"),
                      "听友FM 请求须走带重试的统一出口")
        XCTAssertTrue(src.contains("DioExceptionType.connectionTimeout"),
                      "须覆盖连接超时")
        XCTAssertTrue(src.contains("DioExceptionType.receiveTimeout"),
                      "须覆盖接收超时")
        XCTAssertTrue(src.contains("DioExceptionType.connectionError"),
                      "须覆盖连接错误")
        XCTAssertTrue(src.contains("_isRetryableDioError"),
                      "须有独立的瞬时错误判定")
        XCTAssertTrue(src.contains("Duration(milliseconds: 500)"),
                      "首次重试退避 0.5s")
        XCTAssertTrue(src.contains("Duration(milliseconds: 1000)"),
                      "二次重试退避 1s")
    }

    func testAndroidDiscoverScreenAutoRetryFirstLoad() throws {
        let src = try Self.source("../../android_app/lib/ios_style/discover_screen.dart")
        XCTAssertTrue(src.contains("_autoRetried"),
                      "首屏失败须有自动重试标记")
        XCTAssertTrue(src.contains("_load(autoRetry: true)"),
                      "失败后须自动重发一次加载")
        XCTAssertTrue(src.contains("retryable"),
                      "仅连接级错误可自动重试")
    }

    /// 双端退避阶梯同源（0.5s / 1s），避免一端无重试导致「再点一下才好」。
    func testCrossPlatformBackoffAligned() throws {
        let ios = try Self.source("tingshu/Network/APIClient.swift")
        XCTAssertTrue(ios.contains("[0.5, 1.0, 2.0]"),
                      "iOS 传输层退避阶梯保持 0.5/1/2s")
        let android = try Self.source("../../android_app/lib/ios_style/tingyou_api.dart")
        XCTAssertTrue(android.contains("500") && android.contains("1000"),
                      "Android 重试退避须与 iOS 同量级")
    }

    // MARK: - 版本号

    func testBuildNumber() throws {
        let plist = try Self.source("tingshu/Info.plist")
        XCTAssertTrue(plist.contains("<string>2.3.7</string>"))
        XCTAssertTrue(plist.contains("<string>106</string>"))
        let pubspec = try Self.source("../../android_app/pubspec.yaml")
        XCTAssertTrue(pubspec.contains("version: 2.3.7+55"))
    }

    // MARK: - Helpers

    private static func source(_ rel: String) throws -> String {
        let fileURL = URL(fileURLWithPath: #filePath)
        let root = fileURL
            .deletingLastPathComponent()   // tingshuTests
            .deletingLastPathComponent()   // tingshu (project dir)
        let target = root.appendingPathComponent(rel)
        return try String(contentsOf: target, encoding: .utf8)
    }
}
