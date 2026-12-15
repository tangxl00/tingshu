import XCTest
@testable import tingshu

/// v2.2.5 · build 94 守卫：
/// 1. 双端接入喜马拉雅 + 唔语蜻蜓FM，旧 qingting 从所有用户可选清单隐藏；
/// 2. 喜马拉雅非 v1 章节 / baseInfo reqId / AES-128-ECB 解密链路固化；
/// 3. 双端发现页、音源管理、路由、播放、白名单逐项对齐；
/// 4. 版本落点。
final class Build93FeatureTests: XCTestCase {

    // MARK: - 音源注册与隐藏旧入口

    func testNewSourcesRegisteredAndLegacyQingtingHidden() {
        XCTAssertEqual(SourceRegistry.XIMALAYA, "ximalaya")
        XCTAssertEqual(SourceRegistry.WUYU_QINGTING, "wuyu_qingting")
        XCTAssertEqual(SourceRegistry.displayName(src: "ximalaya"), "喜马拉雅")
        XCTAssertEqual(SourceRegistry.displayName(src: "wuyu_qingting"), "蜻蜓FM")
        XCTAssertTrue(SourceRegistry.isKnown(src: "ximalaya"))
        XCTAssertTrue(SourceRegistry.isKnown(src: "wuyu_qingting"))

        let search = SourceEnabledStore.searchSources
        XCTAssertEqual(search, [SourceRegistry.TINGYOU, SourceRegistry.BILI,
                                SourceRegistry.YTYSXS, SourceRegistry.XIMALAYA,
                                SourceRegistry.WUYU_QINGTING,
                                SourceRegistry.TINGYOU_WEB,
                                SourceRegistry.CHILDREN])
        XCTAssertFalse(search.contains(SourceRegistry.QINGTING),
                       "旧 qingting 必须隐藏，不参与搜索聚合")
        XCTAssertEqual(SourceRegistry.discoverSources,
                       [SourceRegistry.TINGYOU, SourceRegistry.BILI, SourceRegistry.YTYSXS,
                        SourceRegistry.XIMALAYA, SourceRegistry.WUYU_QINGTING,
                        SourceRegistry.CHILDREN],
                       "发现页下拉不含听友FM网站；两清单故意不同")
        XCTAssertTrue(search.contains(SourceRegistry.TINGYOU_WEB),
                      "听友FM网站仍参与搜索聚合")
        XCTAssertFalse(DiscoverCatalog.sourceOptions.map(\.id).contains(SourceRegistry.QINGTING))
        XCTAssertTrue(DiscoverCatalog.sourceOptions.map(\.id).contains(SourceRegistry.XIMALAYA))
        XCTAssertTrue(DiscoverCatalog.sourceOptions.map(\.id).contains(SourceRegistry.WUYU_QINGTING))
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

    func testSourceManagementHidesLegacyQingting() throws {
        let ios = try Self.source("tingshu/UI/Mine/SourceManageScreen.swift")
        XCTAssertTrue(ios.contains("Row(id: SourceRegistry.XIMALAYA"))
        XCTAssertTrue(ios.contains("Row(id: SourceRegistry.WUYU_QINGTING"))
        XCTAssertFalse(ios.contains("Row(id: SourceRegistry.QINGTING"),
                       "音源管理页不得再出现旧蜻蜓入口")
        let android = try Self.source("../../android_app/lib/ios_style/source_manage_screen.dart")
        XCTAssertTrue(android.contains("(id: SourceRegistry.ximalaya"))
        XCTAssertTrue(android.contains("(id: SourceRegistry.wuyuQingting"))
        XCTAssertFalse(android.contains("(id: SourceRegistry.qingting,"),
                       "音源管理页不得再出现旧蜻蜓入口")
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
        XCTAssertTrue(plist.contains("<string>107</string>"),
                      "Info.plist CFBundleVersion 必须为 107")
        XCTAssertTrue(plist.contains("<string>2.3.8</string>"),
                      "CFBundleShortVersionString 必须为 2.3.8")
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
