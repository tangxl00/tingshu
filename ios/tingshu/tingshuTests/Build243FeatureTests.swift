import XCTest
@testable import tingshu

/// v2.4.5 守卫：
/// 1. iOS 立即更新改为 App 内下载 IPA + 系统分享面板（替代跳 Safari）；
/// 2. 镜像候选逐个尝试 + 手动切换 + 复制下载链接兜底（双端）；
/// 3. 版本号 2.4.5 / 114 / 2.4.5+63。
final class Build243FeatureTests: XCTestCase {

    // MARK: - 1. iOS App 内下载 + 文件 App 分享

    func testIOSInAppIPADownloadAndShare() throws {
        let manager = try Self.source("tingshu/Services/IPADownloadManager.swift")
        XCTAssertTrue(manager.contains("final class IPADownloadManager: ObservableObject"),
                      "须有 App 内 IPA 下载管理器")
        XCTAssertTrue(manager.contains("func download(candidates: [String], version: String) async"),
                      "下载须逐个尝试镜像候选")
        XCTAssertTrue(manager.contains("URLSession"), "须用 URLSession 下载，不跳浏览器")
        XCTAssertTrue(manager.contains("case ready(URL)"), "下载成功须带落盘文件 URL")

        let share = try Self.source("tingshu/UI/Components/IPAShareSheet.swift")
        XCTAssertTrue(share.contains("UIActivityViewController"),
                      "须弹系统分享面板把 IPA 交到文件 App / 自签工具")

        let mine = try Self.source("tingshu/UI/Mine/MineScreen.swift")
        XCTAssertTrue(mine.contains("@StateObject private var ipaDownloader = IPADownloadManager()"))
        XCTAssertTrue(mine.contains("ipaDownloader.download("),
                      "立即更新须走 App 内下载")
        XCTAssertTrue(mine.contains(".sheet(isPresented: $showIPAShare)"),
                      "下载完成须弹分享面板")
        XCTAssertFalse(mine.contains("UIApplication.shared.open(url)"),
                       "不得再直接跳 Safari 打开 IPA 直链")
    }

    // MARK: - 2. 镜像切换 + 复制链接兜底（保留历史 needle，双端）

    func testDownloadFallbackBothPlatforms() throws {
        let mine = try Self.source("tingshu/UI/Mine/MineScreen.swift")
        XCTAssertTrue(mine.contains("info.ipaCandidates"), "仍从镜像候选取链接")
        XCTAssertTrue(mine.contains("mirrorIndex"), "仍允许手动切换镜像")
        XCTAssertTrue(mine.contains("自签"), "仍提示需自签安装")
        XCTAssertTrue(mine.contains("复制下载链接"))

        let andMine = try Self.source("../../android_app/lib/ios_style/mine_screen.dart")
        XCTAssertTrue(andMine.contains("复制下载链接"))
        XCTAssertTrue(andMine.contains("Share.share(candidates[idx])"))
    }

    // MARK: - 3. 版本号

    func testVersionLanding243() throws {
        let yml = try Self.source("project.yml")
        XCTAssertTrue(yml.contains("MARKETING_VERSION: 2.4.5"))
        XCTAssertTrue(yml.contains("CURRENT_PROJECT_VERSION: 114"))
        let plist = try Self.source("tingshu/Info.plist")
        XCTAssertTrue(plist.contains("<string>2.4.5</string>"))
        XCTAssertTrue(plist.contains("<string>114</string>"))
        let pubspec = try Self.source("../../android_app/pubspec.yaml")
        XCTAssertTrue(pubspec.contains("version: 2.4.5+63"))
        let meta = try Self.source("../../android_app/lib/core/app_meta.dart")
        XCTAssertTrue(meta.contains("version = '2.4.5'"))
    }

    private static func source(_ rel: String) throws -> String {
        let fileURL = URL(fileURLWithPath: #filePath)
        let root = fileURL
            .deletingLastPathComponent()   // tingshuTests
            .deletingLastPathComponent()   // ios/tingshu (project dir)
        let target = root.appendingPathComponent(rel)
        return try String(contentsOf: target, encoding: .utf8)
    }
}
