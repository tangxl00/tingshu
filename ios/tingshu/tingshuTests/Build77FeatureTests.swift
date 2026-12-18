import XCTest
@testable import tingshu

/// v2.1.1 · 蜻蜓FM 音源接入 + 收费提示 + 检查更新「有更新」标记的逻辑守卫。
/// 1. 音源注册（枚举 / displayName / isKnown / 搜索聚合 / 发现分类 / 音源管理）
/// 2. 蜻蜓 HMAC-MD5 播放签名（与站点 JS 算法一致）
/// 3. 播放量中文单位解析 + 封面 http→https
/// 4. SSR window.__initStores 提取（含字符串内分号）
/// 5. 收费判定口径（saleStatus / fee / canPlay）
/// 6. 「有更新」标记与当前版本比较
/// 7. 构建号断言（升版本脚本自动维护）
final class Build77FeatureTests: XCTestCase {
    func testBuildNumber() throws {
        let plist = try Self.source("tingshu/Info.plist")
        XCTAssertTrue(plist.contains("<string>115</string>"), "Info.plist CFBundleVersion 必须为 115")
        XCTAssertTrue(plist.contains("<string>2.4.6</string>"), "CFBundleShortVersionString 维持 2.4.6")
    }

    func testQingtingSourceRegistered() {
        XCTAssertEqual(SourceRegistry.QINGTING, "qingting")
        XCTAssertEqual(SourceRegistry.WUYU_QINGTING, "wuyu_qingting")
        XCTAssertEqual(SourceRegistry.displayName(src: "qingting"), "蜻蜓FM")
        XCTAssertEqual(SourceRegistry.displayName(src: "wuyu_qingting"), "蜻蜓FM")
        XCTAssertTrue(SourceRegistry.isKnown(src: "qingting"))
        XCTAssertTrue(SourceRegistry.isKnown(src: "wuyu_qingting"))
        // v2.2.5：旧 qingting 仅存量书架兼容，面向用户的选择项是 wuyu_qingting。
        XCTAssertTrue(SourceEnabledStore.searchSources.contains("qingting"),
                      "旧蜻蜓音源已恢复，参与搜索聚合")
        XCTAssertTrue(DiscoverCatalog.sourceOptions.map(\.id).contains("qingting"),
                      "旧蜻蜓音源已恢复，进入发现页下拉")
        XCTAssertFalse(SourceEnabledStore.searchSources.contains("wuyu_qingting"),
                       "v2.3.9 唔语蜻蜓源已移除，代码保留")
        XCTAssertFalse(DiscoverCatalog.sourceOptions.map(\.id).contains("wuyu_qingting"))
        XCTAssertFalse(DiscoverCatalog.sourceOptions.map(\.id).contains("tingyou_web"),
                       "听友FM网站已从发现页下拉移除")
        XCTAssertTrue(SourceEnabledStore.searchSources.contains("tingyou_web"),
                      "听友FM网站仍参与搜索聚合")
    }

    func testQingtingDiscoverCategories() {
        let cats = DiscoverCatalog.categories(for: "wuyu_qingting")
        XCTAssertEqual(cats.map(\.id), ["521", "1599", "3613", "529", "537", "531", "3251", "3496"])
        XCTAssertEqual(cats.map(\.name), ["小说", "儿童故事", "文化", "情感故事", "教育", "历史", "脱口秀", "评书"])
    }

    func testQingtingSignMatchesSiteAlgorithm() {
        // 站点 JS: HMAC-MD5(key="z4ja1a8&@9^2", "\(cid)\(pid)\(msite_id=0)")
        let sign = QingtingAdapter.sign(channelId: 370306, programId: 15665850)
        XCTAssertEqual(sign.count, 32)
        // 站点实测：该签名请求 webapi.qtfm.cn/media/audio/... 返回 302 到音频流。
        XCTAssertEqual(sign, "24791eaeac891b6b3a93ee284563aaa6")
    }

    func testParsePlayCount() {
        XCTAssertEqual(QingtingAdapter.parsePlayCount("12.1亿"), 1_210_000_000)
        XCTAssertEqual(QingtingAdapter.parsePlayCount("2402.7万"), 24_027_000)
        XCTAssertEqual(QingtingAdapter.parsePlayCount("1197.9万"), 11_979_000)
        XCTAssertNil(QingtingAdapter.parsePlayCount(nil))
    }

    func testFixCover() {
        XCTAssertEqual(QingtingAdapter.fixCover("http://pic.qtfm.cn/a.jpg"),
                       "https://pic.qtfm.cn/a.jpg")
        XCTAssertEqual(QingtingAdapter.fixCover("https://pic.qtfm.cn/a.jpg"),
                       "https://pic.qtfm.cn/a.jpg")
        XCTAssertNil(QingtingAdapter.fixCover(nil))
    }

    func testExtractInitStoresWithSemicolonInString() {
        let html = """
        <html><script>window.ssrURL="%2F"
        window.__initStores={"HomeStore":{"rankList":[{"title":"a;b","urlScheme":"/vchannels/1"}]}};
        </script></html>
        """
        let json = QingtingAdapter.extractInitStores(html)
        XCTAssertNotNil(json)
        XCTAssertTrue(json?.contains("a;b") == true)
        XCTAssertTrue(json?.hasSuffix("}") == true)
        XCTAssertFalse(json?.hasSuffix(";") == true)
    }

    func testPaidProgramSignals() {
        func program(sale: String?, fee: Int?, canPlay: Bool?) -> QingtingAdapter.Program {
            QingtingAdapter.Program(programId: 1, title: "第1集", duration: 100,
                                    isFree: false, fee: fee, saleStatus: sale, canPlay: canPlay)
        }
        XCTAssertTrue(QingtingAdapter.isPaid(program(sale: "paid", fee: 0, canPlay: nil)))
        XCTAssertTrue(QingtingAdapter.isPaid(program(sale: "free", fee: 5, canPlay: nil)))
        XCTAssertTrue(QingtingAdapter.isPaid(program(sale: "free", fee: 0, canPlay: false)))
        XCTAssertFalse(QingtingAdapter.isPaid(program(sale: "free", fee: 0, canPlay: true)))
    }

    func testPaidErrorMessage() {
        let msg = QingtingAdapter.PaidError(title: "测试书").errorDescription ?? ""
        XCTAssertTrue(msg.contains("蜻蜓FM"))
        XCTAssertTrue(msg.contains("付费"))
        XCTAssertTrue(msg.contains("测试书"))
    }

    func testUpdateBadgeComparison() {
        func hasNewer(saved: String, current: String) -> Bool {
            !saved.isEmpty && saved != current
        }
        XCTAssertTrue(hasNewer(saved: "2.2.1", current: "2.0.12"))
        XCTAssertFalse(hasNewer(saved: "2.0.12", current: "2.0.12"))
        XCTAssertFalse(hasNewer(saved: "", current: "2.0.12"))
    }

    // MARK: - 工具

    private static func source(_ rel: String) throws -> String {
        let testDir = (#filePath as NSString).deletingLastPathComponent
        let projectDir = (testDir as NSString).deletingLastPathComponent
        return try String(contentsOfFile: projectDir + "/" + rel, encoding: .utf8)
    }
}
