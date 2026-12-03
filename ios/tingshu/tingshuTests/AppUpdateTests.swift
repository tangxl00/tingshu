import XCTest
@testable import tingshu

/// 检查更新回归守卫：
/// - iOS 版本必须从 IPA 资产名解析，不能拿 Release tag（Android 版本号）比较
/// - iOS 点击下载跳 IPA 直链，浏览器下载后由用户自签
final class AppUpdateTests: XCTestCase {

    // MARK: - IPA 资产名解析

    func testParseIPAVersionWithBuild() {
        let parsed = UpdateInfo.parseIPAVersion("TingYou-unsigned-1.4.6-61.ipa")
        XCTAssertEqual(parsed?.version, "1.4.6")
        XCTAssertEqual(parsed?.build, "61")
    }

    func testParseIPAVersionWithoutBuild() {
        let parsed = UpdateInfo.parseIPAVersion("TingYou-unsigned-1.4.7.ipa")
        XCTAssertEqual(parsed?.version, "1.4.7")
        XCTAssertNil(parsed?.build)
    }

    func testParseIPAVersionRejectsOtherAssets() {
        XCTAssertNil(UpdateInfo.parseIPAVersion("tingyou-android-release.apk"))
        XCTAssertNil(UpdateInfo.parseIPAVersion("TingYou-unsigned-1.4.6.ipa.sha256"))
        XCTAssertNil(UpdateInfo.parseIPAVersion("build-logs-abc.zip"))
        XCTAssertNil(UpdateInfo.parseIPAVersion("TingYou-unsigned-abc.ipa"))
    }

    // MARK: - 版本比较

    func testVersionCompare() {
        XCTAssertEqual(UpdateInfo.compare("1.4.6", "1.4.6"), 0)
        XCTAssertEqual(UpdateInfo.compare("1.4.6", "1.4.7"), -1)
        XCTAssertEqual(UpdateInfo.compare("1.4.7", "1.4.6"), 1)
        XCTAssertEqual(UpdateInfo.compare("1.10.0", "1.9.9"), 1)
        XCTAssertEqual(UpdateInfo.compare("2.0", "1.9.9"), 1)
    }

    /// 核心回归：iOS 1.4.6 面对 Release tag 1.2.7（Android 版本）时，
    /// 必须以 IPA 版本为准；没有 IPA 版本时绝不误报有更新。
    func testHasNewerUsesIPAVersionNotTag() {
        // 用纯函数验证：与当前版本比较只看 IPA 版本，tag（Android 版本号）完全不参与。
        XCTAssertFalse(UpdateInfo.isNewer(current: "1.4.7", ipa: nil),
                       "没有 IPA 资产时不应误报更新")
        XCTAssertFalse(UpdateInfo.isNewer(current: "1.4.7", ipa: "1.4.7"),
                       "IPA 与当前版本一致应为最新")
        XCTAssertFalse(UpdateInfo.isNewer(current: "1.4.7", ipa: "1.4.6"),
                       "IPA 更旧不应提示更新")
        XCTAssertTrue(UpdateInfo.isNewer(current: "1.4.6", ipa: "1.4.7"),
                      "IPA 版本更高应提示更新，即使 tag 是 Android 版本号")

        // displayVersion 优先取 IPA 版本，与 tag 无关。
        let info = UpdateInfo(
            latestVersion: "1.2.8", changelog: "", htmlUrl: "", apkUrl: nil,
            ipaUrl: "https://example.com/1.4.7.ipa", iosVersion: "1.4.7", publishedAt: nil
        )
        XCTAssertEqual(info.displayVersion, "1.4.7")
    }

    // MARK: - 源码级守卫

    /// 静态守卫：AppUpdate 必须从 IPA 资产解析 iosVersion，并用它判断 hasNewer。
    func testAppUpdateParsesIPAVersion() throws {
        let src = try Self.source("tingshu/Services/AppUpdate.swift")
        XCTAssertTrue(src.contains("parseIPAVersion"), "必须解析 IPA 资产名")
        XCTAssertTrue(src.contains("iosVersion"), "必须有 iosVersion 字段")
        XCTAssertTrue(src.contains("return Self.isNewer(current: Self.currentVersion, ipa: iosVersion)"),
                      "hasNewer 必须基于 IPA 版本比较，不能基于 Release tag")
        XCTAssertTrue(src.contains("static func isNewer"), "必须有可测试的纯版本判断函数")
    }

    /// 静态守卫：下载按钮优先跳镜像加速链接、可切换原直链，并说明需自签。
    func testMineScreenOpensIPAAndMentionsSideload() throws {
        let src = try Self.source("tingshu/UI/Mine/MineScreen.swift")
        XCTAssertTrue(src.contains("info.ipaCandidates"),
                      "下载必须从镜像候选列表中取链接（首选镜像，可切换）")
        XCTAssertTrue(src.contains("mirrorIndex"),
                      "必须允许用户切换下载源（镜像失效时可改原直链）")
        XCTAssertTrue(src.contains("自签"), "弹窗必须提示用户需自签安装")
    }

    // MARK: - 下载镜像加速（v2.0.8）

    func testMirrorPrimaryUsesFirstPrefix() {
        let raw = "https://github.com/tangxl00/tingshu/releases/download/v2.0.8/TingYou-unsigned-2.0.8-72.ipa"
        XCTAssertEqual(DownloadMirrors.primary(for: raw),
                       "https://ghfast.top/" + raw)
    }

    func testMirrorCandidatesIncludeAllAndDirectFallback() {
        let raw = "https://github.com/tangxl00/tingshu/releases/download/v2.0.8/app.apk"
        let c = DownloadMirrors.candidates(for: raw)
        XCTAssertEqual(c.count, 4, "3 个镜像 + 1 个原直链")
        XCTAssertEqual(c[0], "https://ghfast.top/" + raw)
        XCTAssertEqual(c[1], "https://gh-proxy.com/" + raw)
        XCTAssertEqual(c[2], "https://ghproxy.net/" + raw)
        XCTAssertEqual(c[3], raw, "最后必须是原直链兜底")
    }

    func testMirrorLeavesNonReleaseURLsUntouched() {
        XCTAssertNil(DownloadMirrors.primary(for: nil))
        XCTAssertEqual(DownloadMirrors.primary(for: "https://example.com/a.ipa"),
                       "https://example.com/a.ipa")
        XCTAssertEqual(DownloadMirrors.candidates(for: "https://api.github.com/repos/x"),
                       ["https://api.github.com/repos/x"])
    }

    /// 双端同源守卫：镜像前缀列表必须完全一致，避免单端漏改。
    func testMirrorsMatchAndroidSource() throws {
        let iosSrc = try Self.source("tingshu/Services/AppUpdate.swift")
        let andSrc = try Self.source("../../android_app/lib/services/app_update.dart")
        for prefix in DownloadMirrors.prefixes {
            XCTAssertTrue(iosSrc.contains(prefix), "iOS 须含镜像前缀 \(prefix)")
            XCTAssertTrue(andSrc.contains(prefix), "Android 须含同样镜像前缀 \(prefix)")
        }
    }

    // MARK: - 检查更新 API 多源回退（v2.0.8）

    /// 官方源必须排第一，镜像代理兜底第二；404/403 时依次切换。
    func testApiURLsFallbackOrder() {
        XCTAssertEqual(AppUpdate.apiURLs.count, 3)
        XCTAssertTrue(AppUpdate.apiURLs[0].contains("tencentscf.com/latest"),
                      "首选必须是自有 API 代理（腾讯云函数）")
        XCTAssertTrue(AppUpdate.apiURLs[1].hasPrefix("https://api.github.com/"),
                      "次选必须是官方 GitHub API")
        XCTAssertTrue(AppUpdate.apiURLs[2].contains("gh-proxy.com/https://api.github.com"),
                      "末选必须是 gh-proxy.com 的 API 代理")
    }

    /// 双端同源守卫：API 候选列表必须一致，避免单端漏改导致 403 仍存在。
    func testApiURLsMatchAndroidSource() throws {
        let iosSrc = try Self.source("tingshu/Services/AppUpdate.swift")
        let andSrc = try Self.source("../../android_app/lib/services/app_update.dart")
        for api in AppUpdate.apiURLs {
            XCTAssertTrue(iosSrc.contains(api), "iOS 须含 API 源 \(api)")
            XCTAssertTrue(andSrc.contains(api), "Android 须含同样 API 源 \(api)")
        }
    }

    /// 源码守卫：check 必须遍历 apiURLs 而非固定单源，且带 User-Agent。
    func testCheckIteratesSourcesWithUserAgent() throws {
        let src = try Self.source("tingshu/Services/AppUpdate.swift")
        XCTAssertTrue(src.contains("for api in apiURLs"), "check 必须遍历多源")
        XCTAssertTrue(src.contains("User-Agent"), "必须显式设置 User-Agent，避免 GitHub 拒绝无 UA 请求")
    }

    // MARK: - Helpers

    private static func source(_ rel: String) throws -> String {
        let fileURL = URL(fileURLWithPath: #filePath)
        let root = fileURL
            .deletingLastPathComponent()   // tingshuTests
            .deletingLastPathComponent()   // TingYou (project dir)
        let target = root.appendingPathComponent(rel)
        return try String(contentsOf: target, encoding: .utf8)
    }
}
