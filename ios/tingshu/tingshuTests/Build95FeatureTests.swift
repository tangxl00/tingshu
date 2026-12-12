import XCTest
@testable import tingshu

/// v2.2.6 · build 95 守卫（双端同步）：
/// 1. 付费网关走本地真实签名链路（AES-256-CBC + MD5 + /bp/url2 + 302 解析），
///    token 由用户深链/手动配置，不随云函数下发（仅自己可用）；
/// 2. 双端 token 存储 + 深链 tingshu://settoken?jwt= 写入 + 设置页粘贴入口；
/// 3. 付费章节优先走网关，网关失败回落原「到 App 内收听」提示（行为不变）；
/// 4. iOS 出站白名单在 fail-closed 前提下合并网关下发域；
/// 5. 版本落点 2.2.6 / build 95 / Android 2.2.6+44。
final class Build95FeatureTests: XCTestCase {

    // MARK: - 1. 网关真实签名链路 + token 本地配置

    func testGatewayLocalSigningAlgorithm() throws {
        let gw = try Self.source("tingshu/Services/WuyuGateway.swift")
        // 签名密钥与算法（12/12 真实样本验证）
        XCTAssertTrue(gw.contains("f40787883820a11zd152c83d63265c40"),
                      "须内置已验证的 AES 密钥")
        XCTAssertTrue(gw.contains("kCCAlgorithmAES"), "须用 AES 加密")
        XCTAssertTrue(gw.contains("Insecure.MD5"), "须用 MD5 生成 IV 与签名")
        XCTAssertTrue(gw.contains("/bp/url2/"), "须走网关 url2 签名端点")
        XCTAssertTrue(gw.contains("47.76.165.64:8891"), "须指向已验证的网关地址")
        // Bearer 只发第一跳，跳转后剥离
        XCTAssertTrue(gw.contains("firstHop"), "须区分首跳以剥离 Bearer")
        XCTAssertTrue(gw.contains("noToken"), "须区分未配置 token")
        XCTAssertTrue(gw.contains("authExpired"), "须区分鉴权过期")
    }

    func testOrderPublicSigningAlgorithm() throws {
        let gw = try Self.source("../../android_app/lib/services/wuyu_gateway.dart")
        XCTAssertTrue(gw.contains("f40787883820a11zd152c83d63265c40"),
                      "Android 须内置同一 AES 密钥")
        XCTAssertTrue(gw.contains("AESMode.cbc"), "Android 须用 AES-CBC")
        XCTAssertTrue(gw.contains("md5.convert"), "Android 须用 MD5")
        XCTAssertTrue(gw.contains("/bp/url2/"))
        XCTAssertTrue(gw.contains("47.76.165.64:8891"))
        XCTAssertTrue(gw.contains("firstHop"), "Bearer 只发第一跳")
        XCTAssertTrue(gw.contains("GatewayException.authExpired"))
    }

    func testGatewayConfigModelAndExtraction() throws {
        let cfg = GatewayConfig.from([
            "baseUrl": "https://gw.example.com",
            "resolvePath": "/api/resolve",
            "method": "post",
            "urlKeyPath": "data.url",
            "allowHosts": ["gw.example.com"],
        ])
        XCTAssertNotNil(cfg)
        XCTAssertEqual(cfg?.method, "POST")
        XCTAssertEqual(cfg?.responseURLField, "data.url")
        let items = cfg?.queryItems(source: "ximalaya", albumId: 42, chapterId: 7)
        XCTAssertEqual(items?.first(where: { $0.name == "source" })?.value, "ximalaya")
        XCTAssertEqual(items?.first(where: { $0.name == "albumId" })?.value, "42")
        XCTAssertNil(GatewayConfig.from(["resolvePath": "/api"]))
        let json = Data("{\"data\":{\"url\":\"file:///etc/passwd\"}}".utf8)
        XCTAssertThrowsError(try GatewayConfig.extractURL(from: json, field: "data.url"))
        let ok = Data("{\"data\":{\"url\":\"https://cdn.example.com/a.m4a\"}}".utf8)
        XCTAssertEqual(try GatewayConfig.extractURL(from: ok, field: "data.url"),
                       "https://cdn.example.com/a.m4a")
    }

    func testTokenNotShippedViaCloud() throws {
        let cloud = try Self.source("../../tingyou-update-proxy/index.js")
        XCTAssertTrue(cloud.contains("gateway: GATEWAY_CONFIG"),
                      "/latest 响应保留 gateway 兼容字段")
        XCTAssertFalse(cloud.contains("jwt"), "云函数不得下发 token（须用户自己配置）")
        XCTAssertFalse(cloud.contains("Bearer eyJ"), "云函数不得内置 JWT")
    }

    func testIOSGatewayATSException() throws {
        let plist = try Self.source("tingshu/Info.plist")
        XCTAssertTrue(plist.contains("NSExceptionDomains"), "ATS 须为网关 IP 开明文例外")
        XCTAssertTrue(plist.contains("47.76.165.64"))
        XCTAssertTrue(plist.contains("NSAllowsArbitraryLoads"))
    }

    func testAndroidGatewayCleartext() throws {
        let manifest = try Self.source("../../android_app/android/app/src/main/AndroidManifest.xml")
        XCTAssertTrue(manifest.contains("usesCleartextTraffic=\"true\""),
                      "Android 须允许明文 HTTP 访问网关")
    }

    // MARK: - 2. token 存储 + 深链 + 设置入口

    func testGatewayTokenStoreAndDeeplinkIOS() throws {
        let store = try Self.source("tingshu/Services/WuyuGateway.swift")
        XCTAssertTrue(store.contains("enum GatewayTokenStore"), "iOS 须有 token 存储")
        XCTAssertTrue(store.contains("static func save"), "须支持保存")
        XCTAssertTrue(store.contains("static func clear"), "须支持清除")

        let shortcuts = try Self.source("tingshu/Services/HomeShortcuts.swift")
        XCTAssertTrue(shortcuts.contains("gatewayToken(from url:"), "须有深链解析")
        XCTAssertTrue(shortcuts.contains("settoken"), "须匹配 settoken host")

        let content = try Self.source("tingshu/UI/ContentView.swift")
        XCTAssertTrue(content.contains("GatewayTokenStore.save(jwt)"), "深链须写入 token")

        let mine = try Self.source("tingshu/UI/Mine/MineScreen.swift")
        XCTAssertTrue(mine.contains("网关鉴权 Token"), "设置页须有配置入口")
    }

    func testGatewayTokenStoreAndDeeplinkAndroid() throws {
        let manifest = try Self.source("../../android_app/android/app/src/main/AndroidManifest.xml")
        XCTAssertTrue(manifest.contains("android:scheme=\"tingshu\""),
                      "须注册 tingshu scheme")
        XCTAssertTrue(manifest.contains("android:host=\"settoken\""),
                      "须注册 settoken host")

        let activity = try Self.source("../../android_app/android/app/src/main/kotlin/dev/pages/tingyou/MainActivity.kt")
        XCTAssertTrue(activity.contains("consumeGatewayToken"), "原生须消费深链 token")
        XCTAssertTrue(activity.contains("tingyou/deeplink"), "须有 deep link MethodChannel")

        let app = try Self.source("../../android_app/lib/ios_style/app.dart")
        XCTAssertTrue(app.contains("consumeGatewayToken"), "Dart 冷启动须拉取深链 token")
        XCTAssertTrue(app.contains("GatewayTokenStore.save"), "深链 token 须落本地")

        let mine = try Self.source("../../android_app/lib/ios_style/mine_screen.dart")
        XCTAssertTrue(mine.contains("网关鉴权 Token"), "设置页须有配置入口")
    }

    // MARK: - 3. 付费分流 + 回落

    func testIOSPlaybackGatewayFallback() throws {
        let repo = try Self.source("tingshu/Services/PlaybackRepository.swift")
        XCTAssertTrue(repo.contains("wuyuGateway.resolve"), "付费章须先走网关")
        XCTAssertTrue(repo.contains("QingtingAdapter.isPaid(program)"),
                      "蜻蜓付费判断须保留")
        XCTAssertTrue(repo.contains("XimalayaAdapter.isPaid(track)"),
                      "喜马拉雅付费判断须保留")
        XCTAssertTrue(repo.contains("QingtingAdapter.PaidError(title: program.title)"),
                      "网关失败须回落蜻蜓原提示")
        XCTAssertTrue(repo.contains("XimalayaAdapter.PaidError(title: track.title)"),
                      "网关失败须回落喜马拉雅原提示")
    }

    func testAndroidPlaybackGatewayFallback() throws {
        let router = try Self.source("../../android_app/lib/ios_style/source_router.dart")
        XCTAssertTrue(router.contains("_tryGateway"), "须有网关尝试封装")
        XCTAssertTrue(router.contains("if (chapter.paid)"), "仅付费章走网关")
        XCTAssertTrue(router.contains("WuyuGateway"), "须注入网关客户端")
    }

    // MARK: - 4. 出站白名单合并

    func testIOSAllowlistMergesGatewayHosts() throws {
        let pin = try Self.source("tingshu/Network/CertificatePinning.swift")
        XCTAssertTrue(pin.contains("GatewayConfigStore.current?.allowHosts"),
                      "白名单须合并网关下发域")
        XCTAssertTrue(pin.contains("hasSuffix"), "仍按后缀匹配子域")
    }

    // MARK: - 5. 版本

    func testVersionBumpTo226() throws {
        let yml = try Self.source("project.yml")
        XCTAssertTrue(yml.contains("MARKETING_VERSION: 2.2.6"))
        XCTAssertTrue(yml.contains("CURRENT_PROJECT_VERSION: 95"))
        let plist = try Self.source("tingshu/Info.plist")
        XCTAssertTrue(plist.contains("<string>2.2.6</string>"))
        XCTAssertTrue(plist.contains("<string>95</string>"))
        let pubspec = try Self.source("../../android_app/pubspec.yaml")
        XCTAssertTrue(pubspec.contains("version: 2.2.6+44"))
        let meta = try Self.source("../../android_app/lib/core/app_meta.dart")
        XCTAssertTrue(meta.contains("version = '2.2.6'"))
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
