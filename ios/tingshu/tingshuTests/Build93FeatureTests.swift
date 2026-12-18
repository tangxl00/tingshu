import XCTest
@testable import tingshu

/// v2.3.9 守卫：
/// 1. 唔语解析源 ximalaya / wuyu_qingting 从用户清单移除，常量/适配器/路由代码保留；
/// 2. 听友FM 按 teller 分离喜马拉雅 / 蜻蜓FM，双端清单与链路对齐；
/// 3. 喜马拉雅非 v1 章节 / baseInfo reqId / AES-128-ECB 解密链路固化；
/// 4. 版本落点。
final class Build93FeatureTests: XCTestCase {

    // MARK: - 音源注册与隐藏旧入口

    func testVisibleSourcesUseTellerSplitAndLegacyWuyuSourcesHidden() {
        // 常量、显示名、isKnown 保留：日后恢复只需把两源加回清单。
        XCTAssertEqual(SourceRegistry.XIMALAYA, "ximalaya")
        XCTAssertEqual(SourceRegistry.WUYU_QINGTING, "wuyu_qingting")
        XCTAssertEqual(SourceRegistry.displayName(src: "ximalaya"), "喜马拉雅")
        XCTAssertEqual(SourceRegistry.displayName(src: "wuyu_qingting"), "蜻蜓FM")
        XCTAssertTrue(SourceRegistry.isKnown(src: "ximalaya"))
        XCTAssertTrue(SourceRegistry.isKnown(src: "wuyu_qingting"))

        let search = SourceEnabledStore.searchSources
        XCTAssertEqual(search, [SourceRegistry.TINGYOU, SourceRegistry.BILI,
                                SourceRegistry.YTYSXS, SourceRegistry.TINGYOU_WEB,
                                SourceRegistry.CHILDREN,
                                SourceRegistry.QINGTING])
        XCTAssertFalse(search.contains(SourceRegistry.XIMALAYA))
        XCTAssertFalse(search.contains(SourceRegistry.WUYU_QINGTING))
        XCTAssertTrue(search.contains(SourceRegistry.QINGTING),
                      "v2.4.1 旧蜻蜓音源恢复，参与搜索聚合")
        XCTAssertEqual(SourceRegistry.discoverSources,
                       [SourceRegistry.TINGYOU, SourceRegistry.BILI, SourceRegistry.YTYSXS,
                        SourceRegistry.CHILDREN, SourceRegistry.QINGTING],
                       "发现页下拉不含听友FM网站与唔语解析源；两清单故意不同")
        XCTAssertTrue(search.contains(SourceRegistry.TINGYOU_WEB),
                      "听友FM网站仍参与搜索聚合")
        let visibleOptions = DiscoverCatalog.sourceOptions.map(\.id)
        XCTAssertTrue(visibleOptions.contains(SourceRegistry.QINGTING))
        XCTAssertFalse(visibleOptions.contains(SourceRegistry.XIMALAYA))
        XCTAssertFalse(visibleOptions.contains(SourceRegistry.WUYU_QINGTING))
        XCTAssertFalse(visibleOptions.contains(SourceRegistry.TINGYOU_XIMALAYA),
                      "v2.4.1 teller 喜马入口已移除，存量路由保留")
        XCTAssertTrue(visibleOptions.contains(SourceRegistry.QINGTING))
    }

    func testXimalayaDiscoverCategoriesMatchAndroid() {
        let cats = DiscoverCatalog.categories(for: SourceRegistry.XIMALAYA)
        XCTAssertEqual(cats.map(\.id),
                       ["novel", "radio", "pingshu", "children", "history", "mystery", "romance", "scifi",
                        "xiangsheng", "caijing", "xiqu", "yinyue", "kepu", "guoxue", "lvyou", "ertongyingyu"])
        XCTAssertEqual(cats.map(\.name),
                       ["有声小说", "广播剧", "评书", "儿童故事", "历史", "悬疑推理", "言情", "科幻",
                        "相声", "财经", "戏曲", "音乐", "科普", "国学", "旅游", "儿童英语"])
    }

    func testTellerSplitSourcesWiredOnBothPlatforms() throws {
        let iosAdapter = try Self.source("tingshu/Services/TingyouTellerAdapter.swift")
        XCTAssertTrue(iosAdapter.contains("static let keyword = \"喜马拉雅\""))
        XCTAssertTrue(iosAdapter.contains("static let tellerToken = \"喜马拉雅\""))
        XCTAssertTrue(iosAdapter.contains("static let keyword = \"蜻蜓\""))
        XCTAssertTrue(iosAdapter.contains("static let tellerToken = \"蜻蜓\""))
        let iosWeb = try Self.source("tingshu/Services/TingyouWebAdapter.swift")
        XCTAssertTrue(iosWeb.contains("tellerFilter"))
        XCTAssertTrue(iosWeb.contains("sourceOverride"))
        let iosRouter = try Self.source("tingshu/Services/SourceRouter.swift")
        XCTAssertTrue(iosRouter.contains("case SourceRegistry.TINGYOU_XIMALAYA:"))
        XCTAssertTrue(iosRouter.contains("case SourceRegistry.TINGYOU_QINGTING:"))
        XCTAssertTrue(iosRouter.contains(
            "SourceRegistry.TINGYOU_WEB, SourceRegistry.TINGYOU_XIMALAYA, SourceRegistry.TINGYOU_QINGTING"))
        let iosPlayback = try Self.source("tingshu/Services/PlaybackRepository.swift")
        XCTAssertTrue(iosPlayback.contains(
            "SourceRegistry.TINGYOU_WEB, SourceRegistry.TINGYOU_XIMALAYA, SourceRegistry.TINGYOU_QINGTING"))

        let androidReg = try Self.source("../../android_app/lib/ios_style/source_registry.dart")
        XCTAssertTrue(androidReg.contains("static const String tingyouXimalaya = 'tingyou_ximalaya'"))
        XCTAssertTrue(androidReg.contains("static const String tingyouQingting = 'tingyou_qingting'"))
        XCTAssertTrue(androidReg.contains(
            "tingyou, bili, ytysxs, tingyouWeb, children, qingting"))
        XCTAssertTrue(androidReg.contains(
            "tingyou, bili, ytysxs, children, qingting"))
        let androidAdapter = try Self.source("../../android_app/lib/ios_style/tingyou_teller_api.dart")
        XCTAssertTrue(androidAdapter.contains("tellerFilter: tellerToken, sourceOverride: source"))
        let androidRouter = try Self.source("../../android_app/lib/ios_style/source_router.dart")
        XCTAssertTrue(androidRouter.contains("case SourceRegistry.tingyouXimalaya:"))
        XCTAssertTrue(androidRouter.contains("case SourceRegistry.tingyouQingting:"))
    }

    // MARK: - 喜马拉雅适配器链路

    func testXimalayaAdapterEndpointsArePinned() throws {
        let src = try Self.source("tingshu/Services/XimalayaAdapter.swift")
        XCTAssertTrue(src.contains("/revision/search"), "搜索须走 revision/search")
        XCTAssertTrue(src.contains("/revision/album"), "详情须走 revision/album")
        XCTAssertTrue(src.contains("/revision/album/getTracksList"),
                      "章节须走非 v1 getTracksList")
        XCTAssertFalse(src.contains("/revision/album/v1/getTracksList"),
                       "v1 章节接口返回 webtk缺失，不得回归")
        XCTAssertTrue(src.contains("/mobile-playpage/track/v3/baseInfo/"),
                      "播放须走 baseInfo")
        XCTAssertTrue(src.contains("\"reqId\""), "baseInfo 必须带 reqId，否则 1001 风控")
        XCTAssertTrue(src.contains("aaad3e4fd540b0f79dca95606e72bf93"),
                      "AES key 须与喜马拉雅官方客户端一致")
        XCTAssertTrue(src.contains("kCCOptionECBMode"), "播放地址须 AES-128-ECB 解密")
    }

    /// 用固定密文验证 AES-128-ECB + URL-safe Base64 + PKCS7 解密实现。
    func testXimalayaAESDecryption() throws {
        let cipher = "pX7rCko1ZPLJXbyU3qjcDqAp042BK5yCrhhNlUZEBd4vmj0CE9sxyBXPuyDYJOlD"
        XCTAssertEqual(try XimalayaAdapter.decryptURL(cipher),
                       "https://audiopay.cos.tx.xmcdn.com/test.m4a")
    }

    func testXimalayaCoverNormalization() {
        XCTAssertEqual(XimalayaAdapter.fixCover("//imagev2.xmcdn.com/a.jpg"),
                       "https://imagev2.xmcdn.com/a.jpg")
        XCTAssertEqual(XimalayaAdapter.fixCover("http://imagev2.xmcdn.com/a.jpg"),
                       "https://imagev2.xmcdn.com/a.jpg")
        XCTAssertNil(XimalayaAdapter.fixCover(nil))
    }

    // MARK: - 双端接线

    func testBothPlatformsWireNewSourcesIntoRoutes() throws {
        let iosRouter = try Self.source("tingshu/Services/SourceRouter.swift")
        let iosPlayback = try Self.source("tingshu/Services/PlaybackRepository.swift")
        XCTAssertTrue(iosRouter.contains("case SourceRegistry.XIMALAYA:"))
        XCTAssertTrue(iosRouter.contains("case SourceRegistry.WUYU_QINGTING:"))
        XCTAssertTrue(iosPlayback.contains("case SourceRegistry.XIMALAYA:"))
        XCTAssertTrue(iosPlayback.contains("SourceRegistry.WUYU_QINGTING"))

        let androidRouter = try Self.source("../../android_app/lib/ios_style/source_router.dart")
        XCTAssertTrue(androidRouter.contains("case SourceRegistry.ximalaya:"))
        XCTAssertTrue(androidRouter.contains("case SourceRegistry.wuyuQingting:"))
        XCTAssertTrue(androidRouter.contains("XimalayaApi"))
    }

    func testSourceManagementUsesTellerSplitSources() throws {
        let ios = try Self.source("tingshu/UI/Mine/SourceManageScreen.swift")
        XCTAssertFalse(ios.contains("Row(id: SourceRegistry.TINGYOU_XIMALAYA"),
                      "v2.4.1 teller 喜马管理行已移除")
        XCTAssertTrue(ios.contains("Row(id: SourceRegistry.QINGTING"))
        XCTAssertFalse(ios.contains("Row(id: SourceRegistry.XIMALAYA"),
                       "唔语解析喜马拉雅已从音源管理移除，代码保留在仓库")
        XCTAssertFalse(ios.contains("Row(id: SourceRegistry.WUYU_QINGTING"),
                       "唔语解析蜻蜓FM已从音源管理移除，代码保留在仓库")
        XCTAssertTrue(ios.contains("Row(id: SourceRegistry.QINGTING"),
                      "旧 qingting 已恢复为唯一蜻蜓入口")
        let android = try Self.source("../../android_app/lib/ios_style/source_manage_screen.dart")
        XCTAssertFalse(android.contains("(id: SourceRegistry.tingyouXimalaya"),
                      "v2.4.1 teller 喜马管理行已移除")
        XCTAssertTrue(android.contains("(id: SourceRegistry.qingting"))
        XCTAssertFalse(android.contains("(id: SourceRegistry.ximalaya"),
                       "唔语解析喜马拉雅已从音源管理移除，代码保留在仓库")
        XCTAssertFalse(android.contains("(id: SourceRegistry.wuyuQingting"),
                       "唔语解析蜻蜓FM已从音源管理移除，代码保留在仓库")
        XCTAssertTrue(android.contains("(id: SourceRegistry.qingting,"),
                      "旧 qingting 已恢复为唯一蜻蜓入口")
    }

    func testAndroidXimalayaAdapterMatchesIOSSurface() throws {
        let src = try Self.source("../../android_app/lib/ios_style/ximalaya_api.dart")
        XCTAssertTrue(src.contains("revision/album/getTracksList"))
        XCTAssertFalse(src.contains("revision/album/v1/getTracksList"))
        XCTAssertTrue(src.contains("mobile-playpage/track/v3/baseInfo"))
        XCTAssertTrue(src.contains("'reqId': reqId"))
        XCTAssertTrue(src.contains("aaad3e4fd540b0f79dca95606e72bf93"))
        XCTAssertTrue(src.contains("AESMode.ecb"))
        let pubspec = try Self.source("../../android_app/pubspec.yaml")
        XCTAssertTrue(pubspec.contains("encrypt:"), "Android 需 encrypt 包做 AES-ECB 解密")
    }

    func testAllowlistAdmitsXimalayaHosts() {
        XCTAssertTrue(PinnedDomainAllowlist.isAllowed("www.ximalaya.com"))
        XCTAssertTrue(PinnedDomainAllowlist.isAllowed("pc.ximalaya.com"))
        XCTAssertTrue(PinnedDomainAllowlist.isAllowed("imagev2.xmcdn.com"))
        XCTAssertTrue(PinnedDomainAllowlist.isAllowed("audiopay.cos.tx.xmcdn.com"))
        XCTAssertFalse(PinnedDomainAllowlist.isAllowed("www.ximalaya.com.evil.com"))
    }

    // MARK: - 版本

    func testBuildNumber() throws {
        let plist = try Self.source("tingshu/Info.plist")
        XCTAssertTrue(plist.contains("<string>115</string>"),
                      "Info.plist CFBundleVersion 必须为 115")
        XCTAssertTrue(plist.contains("<string>2.4.6</string>"),
                      "CFBundleShortVersionString 必须为 2.4.6")
    }

    // MARK: - 工具

    private static func source(_ rel: String) throws -> String {
        let testDir = (#filePath as NSString).deletingLastPathComponent
        let projectDir = (testDir as NSString).deletingLastPathComponent
        let path = projectDir + "/" + rel
        guard FileManager.default.fileExists(atPath: path) else {
            XCTFail("\(rel) 不存在：\(path)")
            throw NSError(domain: "TestSourceMissing", code: 1)
        }
        return try String(contentsOfFile: path, encoding: .utf8)
    }
}
