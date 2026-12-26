import XCTest
@testable import tingshu

/// v2.5.4：Android「立即更新」主按钮恢复应用内下载安装；iOS 仍跳浏览器。
/// 保留镜像切换与复制下载链接兜底；失败回退浏览器直链。
final class Build247FeatureTests: XCTestCase {
    private static func source(_ rel: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(rel), encoding: .utf8)
    }

    // MARK: - 1. iOS 主按钮跳浏览器

    func testIOSMainButtonOpensBrowser() throws {
        let mine = try Self.source("tingshu/UI/Mine/MineScreen.swift")
        XCTAssertTrue(mine.contains("openDownload(for: info)"), "主按钮仍调用 openDownload")
        XCTAssertTrue(mine.contains("UIApplication.shared.open(u)"), "须跳浏览器打开直链")
        XCTAssertTrue(mine.contains("let link = candidates.indices.contains(mirrorIndex)"),
                      "须按选中镜像取直链")
        XCTAssertFalse(mine.contains("ipaDownloader.download("), "不再 App 内下载")
        XCTAssertFalse(mine.contains("showIPAShare"), "不再弹分享面板")
        XCTAssertFalse(mine.contains("ipaIsDownloading"), "不再有下载中态")
        XCTAssertTrue(mine.contains("复制下载链接"), "保留复制直链兜底")
        XCTAssertTrue(mine.contains("UIApplication.shared.open"), "备用直链仍在")
        // 代码保留供存量
        XCTAssertTrue(try Self.source("tingshu/Services/IPADownloadManager.swift")
            .contains("final class IPADownloadManager"))
        XCTAssertTrue(try Self.source("tingshu/UI/Components/IPAShareSheet.swift")
            .contains("UIActivityViewController"))
    }

    // MARK: - 2. Android 主按钮跳浏览器

    func testAndroidMainButtonInstallsInApp() throws {
        let mine = try Self.source("../../android_app/lib/ios_style/mine_screen.dart")
        XCTAssertTrue(mine.contains("ApkInstaller.download("), "主按钮须应用内下载")
        XCTAssertTrue(mine.contains("ApkInstaller.install("), "主按钮须拉起系统安装器")
        XCTAssertTrue(mine.contains("ApkInstaller.canInstallUnknownApps()"), "须检查未知来源权限")
        XCTAssertTrue(mine.contains("ApkInstaller.openInstallSettings()"), "须引导未知来源授权")
        XCTAssertTrue(mine.contains("_installing"), "须有安装中态")
        XCTAssertTrue(mine.contains("_mirrorIndex.clamp"), "须按选中镜像取直链")
        XCTAssertTrue(mine.contains("Browser.open(url)"), "失败须回退浏览器直链")
        XCTAssertTrue(mine.contains("SharePlus.instance.share(ShareParams(text: candidates[idx]))"),
                      "保留分享选中镜像直链的兜底操作")
        // Channel 代码保留供存量
        XCTAssertTrue(try Self.source("../../android_app/android/app/src/main/kotlin/dev/pages/tingyou/MainActivity.kt")
            .contains("\"tingyou/apk_installer\""), "原生 Channel 保留供存量")
    }

    // MARK: - 3. 双端提示文案

    func testHintTextUpdatedBothPlatforms() throws {
        let ios = try Self.source("tingshu/UI/Mine/MineScreen.swift")
        XCTAssertFalse(ios.contains("v2.4.7 起"), "更新提示不得含过时版本号")
        let and = try Self.source("../../android_app/lib/ios_style/mine_screen.dart")
        XCTAssertTrue(and.contains("Icons.system_update_rounded"), "Android 主按钮图标须体现安装")
    }

    // MARK: - 4. 版本号

    func testVersionLanding247() throws {
        let yml = try Self.source("project.yml")
        XCTAssertTrue(yml.contains("MARKETING_VERSION: 2.7.3"))
        XCTAssertTrue(yml.contains("CURRENT_PROJECT_VERSION: 136"))
        let plist = try Self.source("tingshu/Info.plist")
        XCTAssertTrue(plist.contains("<string>2.7.3</string>"))
        XCTAssertTrue(plist.contains("<string>136</string>"))
        let pubspec = try Self.source("../../android_app/pubspec.yaml")
        XCTAssertTrue(pubspec.contains("version: 2.7.3+85"))
        let meta = try Self.source("../../android_app/lib/core/app_meta.dart")
        XCTAssertTrue(meta.contains("version = '2.7.3'"))
    }

    // MARK: - 5. 发现页三段式（所有音源）

    func testThreeGroupsAllSourcesBothPlatforms() {
        // 所有可选音源都有分段，且展平后与 categories 一致。
        for src in DiscoverCatalog.sourceOptions.map(\.id) {
            let groups = DiscoverCatalog.groups(for: src)
            XCTAssertFalse(groups.isEmpty, "音源 \(src) 缺少分段")
            XCTAssertEqual(groups.flatMap { $0.categories }.map(\.id),
                           DiscoverCatalog.categories(for: src).map(\.id))
        }
        // 听友三段命名
        XCTAssertEqual(DiscoverCatalog.groups(for: SourceRegistry.TINGYOU).map(\.name),
                       ["榜单", "评书", "小说"])
    }

    func testTingyouCategoryCodeRoutingBothPlatforms() throws {
        XCTAssertEqual(DiscoverCatalog.parseTingyouCategory("c1")?.cat, 1)
        XCTAssertNil(DiscoverCatalog.parseTingyouCategory("c1")?.type)
        XCTAssertEqual(DiscoverCatalog.parseTingyouCategory("c1t12")?.type, 12)
        XCTAssertNil(DiscoverCatalog.parseTingyouCategory("recommend"))

        let iosRouter = try Self.source("tingshu/Services/SourceRouter.swift")
        XCTAssertTrue(iosRouter.contains("DiscoverCatalog.parseTingyouCategory(categoryId)"))
        XCTAssertTrue(iosRouter.contains("albumRepository.category(page: page"))
        let andRouter = try Self.source("../../android_app/lib/ios_style/source_router.dart")
        XCTAssertTrue(andRouter.contains("DiscoverCatalog.parseTingyouCategory(categoryId)"))
        XCTAssertTrue(andRouter.contains("_tingyou.category("))
        let andApi = try Self.source("../../android_app/lib/ios_style/tingyou_api.dart")
        XCTAssertTrue(andApi.contains("Future<({List<AppAlbum> items, bool hasMore})> category("))
    }

    func testThreeGroupUIBothPlatforms() throws {
        let ios = try Self.source("tingshu/UI/Discover/DiscoverScreen.swift")
        XCTAssertTrue(ios.contains("selectedGroupId"))
        // v2.5.0：一级分段改为 enumerated 四色胶囊（整组居中），旧的 ForEach(groups) 已移除
        XCTAssertTrue(ios.contains("ForEach(Array(groups.enumerated())"))
        XCTAssertTrue(ios.contains("capsuleColor(at: index)"))
        let and = try Self.source("../../android_app/lib/ios_style/discover_screen.dart")
        XCTAssertTrue(and.contains("_groupId"))
        XCTAssertTrue(and.contains("void _switchGroup(String groupId)"))
        XCTAssertTrue(and.contains("groups.asMap().entries.expand"))
        // v2.5.0：音源名进入蓝色胶囊，旧 Text(SourceRegistry.displayName(_source), 已移除
        XCTAssertTrue(and.contains("SourceRegistry.displayName(_source),"))
        XCTAssertTrue(and.contains("_capsuleChild("))
        XCTAssertFalse(and.contains("音源：${SourceRegistry.displayName(_source)}"))
    }
}
