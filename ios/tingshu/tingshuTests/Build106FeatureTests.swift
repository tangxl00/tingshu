import XCTest
@testable import tingshu

/// v2.3.7 守卫：部分设备系统时钟偏差达数十分钟，签名时间戳 t 落在网关 ±5 分钟
/// 窗口外被判 403 PLAY_SIGNATURE_INVALID（expired_or_future），表现为「播放签名已失效」。
/// 修复：ServerClock 从网关响应的 Date 头算 offset，sign() 默认时间源改为 now+offset。
/// 两端对称：iOS ServerClock enum / Android ServerClock class。
final class Build106FeatureTests: XCTestCase {

    // MARK: - iOS：ServerClock 存在且签名默认用校准时间

    func testIOSServerClockDrivesSignTimestamp() throws {
        let src = try Self.source("tingshu/Services/WuyuGateway.swift")
        // ServerClock 定义齐全
        XCTAssertTrue(src.contains("enum ServerClock"), "须有 iOS ServerClock")
        XCTAssertTrue(src.contains("static let offsetKey = \"tingyouClockOffsetV1\""),
                      "offset 持久化 key 须稳定")
        // 从 Date 头算 offset = 服务器ms − 本地ms
        XCTAssertTrue(src.contains("value(forHTTPHeaderField: \"Date\")"),
                      "须从网关响应 Date 头读服务器时间")
        XCTAssertTrue(src.contains("let next = serverMs - localMs"),
                      "offset 须为服务器时间减本地时间")
        // 成功才写 offset（失败不改）
        XCTAssertTrue(src.contains("UserDefaults.standard.set(next, forKey: offsetKey)"),
                      "校准成功须持久化 offset")
        // sign 默认时间源改为 ServerClock.nowMs()
        XCTAssertTrue(src.contains("let ts = t ?? ServerClock.nowMs()"),
                      "签名默认时间戳须用服务端校准时间，而非 Date()")
        // resolve 与 verify 入口都校准
        XCTAssertEqual(Self.count(of: "await ServerClock.calibrateIfNeeded(session: session)", in: src),
                       2, "resolve 与 verify 入口都须先校准时间")
    }

    // MARK: - Android：对称的 ServerClock

    func testAndroidServerClockDrivesSignTimestamp() throws {
        let src = try Self.source("../../android_app/lib/services/wuyu_gateway.dart")
        XCTAssertTrue(src.contains("class ServerClock"), "须有 Android ServerClock")
        XCTAssertTrue(src.contains("static const String _offsetKey = 'tingyouClockOffsetV1'"),
                      "offset 持久化 key 须与 iOS 对称")
        XCTAssertTrue(src.contains("HttpDate.parse(date)"),
                      "须解析网关 Date 头为服务器时间")
        XCTAssertTrue(src.contains("final next = serverMs - localMs"),
                      "offset 须为服务器时间减本地时间")
        XCTAssertTrue(src.contains("final ts = t ?? ServerClock.nowMs()"),
                      "签名默认时间戳须用服务端校准时间")
        XCTAssertEqual(Self.count(of: "await ServerClock.calibrateIfNeeded(_dio)", in: src),
                       2, "resolve 与 verify 入口都须先校准时间")
    }

    // MARK: - 失败降级：校准失败不得阻断播放

    func testCalibrationFailureDegradesToLocalTime() throws {
        let ios = try Self.source("tingshu/Services/WuyuGateway.swift")
        // iOS calibrate 失败返回 false（不抛），offset 保持 0 → 降级本地时间
        let cal = Self.block(of: "static func calibrate(session: URLSession)", in: ios)
        XCTAssertTrue(cal.contains("} catch { return false }"),
                      "校准失败须静默返回 false，不得抛出阻断播放")
        let and = try Self.source("../../android_app/lib/services/wuyu_gateway.dart")
        let acal = Self.block(of: "static Future<bool> calibrate(Dio dio)", in: and)
        XCTAssertTrue(acal.contains("} catch (_) {"),
                      "Android 校准失败须静默降级")
    }

    // MARK: - 版本落点（合入未发版的 2.3.7）

    func testVersionLanding() throws {
        let yml = try Self.source("project.yml")
        XCTAssertTrue(yml.contains("MARKETING_VERSION: 2.3.7"))
        XCTAssertTrue(yml.contains("CURRENT_PROJECT_VERSION: 106"))
        let plist = try Self.source("tingshu/Info.plist")
        XCTAssertTrue(plist.contains("<string>2.3.7</string>"))
        XCTAssertTrue(plist.contains("<string>106</string>"))
        let pubspec = try Self.source("../../android_app/pubspec.yaml")
        XCTAssertTrue(pubspec.contains("version: 2.3.7+55"))
        let meta = try Self.source("../../android_app/lib/core/app_meta.dart")
        XCTAssertTrue(meta.contains("version = '2.3.7'"))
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

    private static func count(of needle: String, in src: String) -> Int {
        var n = 0
        var search = src.startIndex
        while let r = src.range(of: needle, range: search..<src.endIndex) {
            n += 1
            search = r.upperBound
        }
        return n
    }

    private static func block(of keyword: String, in src: String) -> String {
        guard let start = src.range(of: keyword) else { return "" }
        var depth = 0
        var started = false
        var end = src.endIndex
        var i = start.lowerBound
        while i < src.endIndex {
            let ch = src[i]
            if ch == "{" { depth += 1; started = true }
            else if ch == "}" {
                depth -= 1
                if started && depth == 0 {
                    end = src.index(after: i)
                    break
                }
            }
            i = src.index(after: i)
        }
        return String(src[start.lowerBound..<end])
    }
}
