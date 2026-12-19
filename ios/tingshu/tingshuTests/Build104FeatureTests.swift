import XCTest
@testable import tingshu

/// v2.3.5 守卫：修复 Android 喜马接口 `Content-Type: text/plain` 导致
/// Dio `get<Map<String,dynamic>>` 拿到 String、`root['data']` 崩溃 →
/// 音源检测「不可用」+ 发现页选喜马加载失败。
/// iOS `JSONDecoder().decode(data)` 无视 Content-Type，本就正确，不改实现只加守卫。
final class Build104FeatureTests: XCTestCase {

    // MARK: - Android：四处响应必须显式解析，不依赖 Dio Content-Type

    func testAndroidXimalayaExplicitJsonDecode() throws {
        let api = try Self.source("../../android_app/lib/ios_style/ximalaya_api.dart")
        XCTAssertFalse(api.contains("_dio.get<Map<String, dynamic>>"),
                       "喜马 search/detail/chapters 返回 text/plain，get<Map> 会得到 String 而崩溃")
        XCTAssertTrue(api.contains("_dio.get<dynamic>"),
                      "须用 get<dynamic> 拿原始响应自行解析")
        XCTAssertTrue(api.contains("jsonDecode(body)"),
                      "必须显式 jsonDecode 兼容 text/plain")
        XCTAssertTrue(api.contains("Map<String, dynamic> _asJsonMap(Object? body)"),
                      "须有统一 helper 兜底 Map/String 两种响应形态")
        XCTAssertEqual(api.components(separatedBy: "_asJsonMap(res.data)").count - 1, 4,
                       "search/detail/chaptersPage/playUrl 四处都须走显式解析")
    }

    // MARK: - iOS：JSONDecoder 无视 Content-Type 的范式不得被改坏

    func testIOSXimalayaStillDecodesDataDirectly() throws {
        let adapter = try Self.source("tingshu/Services/XimalayaAdapter.swift")
        XCTAssertTrue(adapter.contains("JSONDecoder()"),
                      "iOS 仍须直接 decode Data，不依赖 Content-Type")
    }

    // MARK: - 版本落点

    func testVersionLanding() throws {
        let yml = try Self.source("project.yml")
        XCTAssertTrue(yml.contains("MARKETING_VERSION: 2.4.7"))
        XCTAssertTrue(yml.contains("CURRENT_PROJECT_VERSION: 116"))
        let plist = try Self.source("tingshu/Info.plist")
        XCTAssertTrue(plist.contains("<string>2.4.7</string>"))
        XCTAssertTrue(plist.contains("<string>116</string>"))
        let pubspec = try Self.source("../../android_app/pubspec.yaml")
        XCTAssertTrue(pubspec.contains("version: 2.4.7+65"))
        let meta = try Self.source("../../android_app/lib/core/app_meta.dart")
        XCTAssertTrue(meta.contains("version = '2.4.7'"))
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
