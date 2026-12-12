import XCTest
@testable import tingshu

/// v2.2.6 · build 95 守卫（双端同步）：
/// 1. 付费网关配置驱动：地址/路径/鉴权/响应字段全部来自云函数下发，App 不写死端点；
/// 2. 双端 token 存储 + 深链 tingshu://settoken?jwt= 写入 + 设置页粘贴入口；
/// 3. 付费章节优先走网关，网关失败回落原「到 App 内收听」提示（行为不变）；
/// 4. iOS 出站白名单在 fail-closed 前提下合并网关下发域；
/// 5. 版本落点 2.2.6 / build 95 / Android 2.2.6+44。
final class Build95FeatureTests: XCTestCase {

    // MARK: - 1. 网关配置驱动

    func testGatewayConfigIsCloudDriven() throws {
        let cloud = try Self.source("../../tingyou-update-proxy/index.js")
        XCTAssertTrue(cloud.contains("GATEWAY_CONFIG"),
                      "云函数须下发网关配置常量")
        XCTAssertTrue(cloud.contains("gateway: GATEWAY_CONFIG"),
                      "/latest 响应须附带 gateway 字段")
        XCTAssertTrue(cloud.contains("enabled: false"),
                      "网关默认关闭：未抓包确认前不得发起请求")
        XCTAssertFalse(cloud.contains("47.76.165.64"),
                       "云函数不得写死网关 IP（改版即失效，须抓包后配置）")
    }

    func testIOSGatewayClientHasNoHardcodedEndpoint() throws {
        let gw = try Self.source("tingshu/Services/WuyuGateway.swift")
        XCTAssertTrue(gw.contains("struct GatewayConfig"),
                      "须有配置模型")
        XCTAssertTrue(gw.contains("baseUrl"), "配置须含网关地址")
        XCTAssertTrue(gw.contains("resolvePath"), "配置须含解析路径")
        XCTAssertTrue(gw.contains("responseURLField"), "配置须含响应字段路径")
        XCTAssertFalse(gw.contains("47.76"), "App 不得写死网关地址")
        XCTAssertFalse(gw.contains("/bp/url2"), "App 不得写死已失效的网关路径")
        XCTAssertTrue(gw.contains("GatewayError.noToken"), "须区分未配置 token")
        XCTAssertTrue(gw.contains("GatewayError.authExpired"), "须区分鉴权过期")
    }

    func testGatewayConfigParsingAndExtraction() throws {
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

        // 缺 baseUrl 的配置须被拒绝（fail-closed）
        XCTAssertNil(GatewayConfig.from(["resolvePath": "/api"]))
        // 非 http 直链须拒绝
        let json = Data("{\"data\":{\"url\":\"file:///etc/passwd\"}}".utf8)
        XCTAssertThrowsError(try GatewayConfig.extractURL(from: json, field: "data.url"))
        let ok = Data("{\"data\":{\"url\":\"https://cdn.example.com/a.m4a\"}}".utf8)
        XCTAssertEqual(try GatewayConfig.extractURL(from: ok, field: "data.url"),
                       "https://cdn.example.com/a.m4a")
    }

    func testAndroidGatewayClientMirror() throws {
        let gw = try Self.source("../../android_app/lib/services/wuyu_gateway.dart")
        XCTAssertTrue(gw.contains("class GatewayConfig"))
        XCTAssertTrue(gw.contains("class WuyuGateway"))
        XCTAssertTrue(gw.contains("responseUrlField"))
        XCTAssertFalse(gw.contains("47.76"), "Android 不得写死网关地址")
        XCTAssertFalse(gw.contains("/bp/url2"))
        XCTAssertTrue(gw.contains("GatewayException.authExpired"))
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
