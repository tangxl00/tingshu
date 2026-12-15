import XCTest
@testable import tingshu

/// v2.2.2 守卫：音源配置化下发（换域无需更新 App，双端对称）。
/// - 单一配置源 source_config.json → 生成器产出双端内置基线（apiBase/fallback/headers/allowedHosts）
/// - 云函数 /latest 附带 source_config；双端 check() 顺带刷新缓存
/// - 端点运行时切换：主域 → fallback，会话内记忆可用端点
/// - iOS 白名单 = 内置基线 ∪ 运行时配置；fail-closed 语义不变
/// - 版本号 2.2.2 / build 91 / Android build 40
final class Build91FeatureTests: XCTestCase {

    // MARK: - 单一配置源与生成物

    func testSourceConfigSingleTruthAndGeneratedBaselines() throws {
        let json = try Self.repoSource("source_config.json")
        XCTAssertTrue(json.contains("\"apiBase\""), "配置源须声明 apiBase")
        XCTAssertTrue(json.contains("\"fallback\""), "配置源须声明 fallback")
        XCTAssertTrue(json.contains("\"headers\""), "配置源须声明 headers")
        XCTAssertTrue(json.contains("\"allowedHosts\""), "配置源须声明 allowedHosts")
        XCTAssertTrue(json.contains("x-listening-timezone"), "配置源须含时区头")
        XCTAssertTrue(json.contains("tingyoufm.com"), "配置源主域须为新域")

        let swift = try Self.source("tingshu/Services/SourceConfig.swift")
        XCTAssertTrue(swift.contains("static let apiBase"), "iOS 生成物须有内置基线 apiBase")
        XCTAssertTrue(swift.contains("static func from"), "iOS 须能解析运行时配置")
        XCTAssertTrue(swift.contains("SourceConfigStore"), "iOS 须持久化运行时配置")

        let dart = try Self.repoSource("android_app/lib/services/source_config.dart")
        XCTAssertTrue(dart.contains("class SourceConfigBaseline"), "安卓生成物须有内置基线")
        XCTAssertTrue(dart.contains("RemoteSourceConfig.fromMap"), "安卓须能解析运行时配置")
        XCTAssertTrue(dart.contains("class SourceConfigStore"), "安卓须持久化运行时配置")
    }

    // MARK: - 云函数下发

    func testProxySendsSourceConfig() throws {
        // 云函数不在 iOS/Android 工程树内，走仓库根相对定位
        let idx = try Self.repoSource("tingyou-update-proxy/index.js")
        XCTAssertTrue(idx.contains("source_config: SOURCE_CONFIG"),
                      "云函数 /latest 须附带 source_config 字段")
        XCTAssertTrue(idx.contains("apiBase: 'https://tingyoufm.com/listening-api/'"),
                      "云函数配置主域须与单一配置源一致")
    }

    func testBothClientsRefreshConfigOnUpdateCheck() throws {
        let ios = try Self.source("tingshu/Services/AppUpdate.swift")
        XCTAssertTrue(ios.contains("json[\"source_config\"] as? [String: Any]"),
                      "iOS 检查更新须顺带解析云函数下发的配置")
        XCTAssertTrue(ios.contains("SourceConfigStore.apply(sourceCfg)"),
                      "iOS 须把运行时配置写入缓存")

        let android = try Self.repoSource("android_app/lib/services/app_update.dart")
        XCTAssertTrue(android.contains("data['source_config'] != null"),
                      "安卓检查更新须顺带解析云函数下发的配置")
        XCTAssertTrue(android.contains("SourceConfigStore.apply(data['source_config'])"),
                      "安卓须把运行时配置写入缓存")
    }

    // MARK: - 端点切换（fallback）

    func testIOSUsesConfigDrivenEndpointFallback() throws {
        let src = try Self.source("tingshu/Network/APIClient.swift")
        XCTAssertTrue(src.contains("SourceConfigStore.current.bases"),
                      "iOS 端点候选须来自运行时配置")
        XCTAssertTrue(src.contains("executeWithFallback"),
                      "iOS 听友FM 请求须走带 fallback 的入口")
        XCTAssertTrue(src.contains("sessionPreferredBase"),
                      "iOS 须在会话内记忆可用端点")
    }

    func testAndroidUsesConfigDrivenEndpointFallback() throws {
        let src = try Self.repoSource("android_app/lib/ios_style/tingyou_api.dart")
        XCTAssertTrue(src.contains("SourceConfigStore.current.bases"),
                      "安卓端点候选须来自运行时配置")
        XCTAssertTrue(src.contains("_orderedBases"),
                      "安卓须按配置顺序遍历端点")
        XCTAssertTrue(src.contains("_preferredBase = base"),
                      "安卓须在会话内记忆可用端点")
    }

    // MARK: - 白名单合并（fail-closed 不放松）

    func testIOSAllowlistUnionsRuntimeConfig() throws {
        let src = try Self.source("tingshu/Network/CertificatePinning.swift")
        XCTAssertTrue(src.contains("SourceConfigStore.current.allowedHosts"),
                      "iOS 白名单须合并运行时配置")
        // fail-closed 仍在：非白名单 host 必须被拒（运行时基线只含已登记音源域）
        XCTAssertFalse(PinnedDomainAllowlist.isAllowed("evil.com"))
        XCTAssertFalse(PinnedDomainAllowlist.isAllowed("tingyoufm.com.evil.com"))
        XCTAssertTrue(PinnedDomainAllowlist.isAllowed("fmfm.fdhtbz.cn"),
                      "音频直链域须放行（基线 ∪ 运行时）")
    }

    // MARK: - 版本号

    func testBuildNumber() throws {
        let plist = try Self.source("tingshu/Info.plist")
        XCTAssertTrue(plist.contains("<string>2.3.8</string>"))
        XCTAssertTrue(plist.contains("<string>107</string>"))
        let pubspec = try Self.repoSource("android_app/pubspec.yaml")
        XCTAssertTrue(pubspec.contains("version: 2.3.8+56"))
    }

    // MARK: - Helpers

    /// 工程树内文件（相对 tingshuTests 上溯两级到 ios/tingshu）
    private static func source(_ rel: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(rel), encoding: .utf8)
    }

    /// 仓库根文件：从 tingshuTests 上溯四级（tingshuTests → tingshu → ios → repo root）
    private static func repoSource(_ rel: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(rel), encoding: .utf8)
    }
}
