import XCTest
@testable import tingshu

/// v2.4.4 守卫：
/// 1. 匿名设备标识双端持久化（UserDefaults / SharedPreferences），仅用于 DAU 去重；
/// 2. 仅自有云函数源带 X-Device-Id，GitHub 官方/代理源不带；
/// 3. 云函数只存 SHA-256 摘要，/stats 暴露 dau / newDevices / totalDevices；
/// 4. 版本号 2.4.4 / 113 / 2.4.4+62。
final class Build244FeatureTests: XCTestCase {

    // MARK: - 1. 匿名设备标识（双端）

    func testDeviceIdPersistedBothPlatforms() throws {
        let ios = try Self.source("tingshu/Services/DeviceIdStore.swift")
        XCTAssertTrue(ios.contains("UUID().uuidString"), "iOS 须生成匿名 UUID")
        XCTAssertTrue(ios.contains("UserDefaults.standard.set(fresh, forKey: key)"),
                      "iOS 设备 ID 须持久化，卸载重装才视为新设备")
        XCTAssertFalse(ios.contains("login") && ios.contains("password"),
                       "设备 ID 不得引入登录/密码语义")

        let and = try Self.source("../../android_app/lib/services/device_id.dart")
        XCTAssertTrue(and.contains("Random.secure()"), "Android 须用安全随机源生成 UUID v4")
        XCTAssertTrue(and.contains("prefs.setString(_key, fresh)"),
                      "Android 设备 ID 须持久化")
        XCTAssertFalse(and.contains("login") && and.contains("password"),
                       "设备 ID 不得引入登录/密码语义")
    }

    // MARK: - 2. 请求头仅对自有云函数

    func testDeviceHeaderOnlyForProxy() throws {
        let ios = try Self.source("tingshu/Services/AppUpdate.swift")
        XCTAssertTrue(ios.contains("X-Device-Id"), "iOS 须上报匿名设备 ID")
        XCTAssertTrue(ios.contains("if url.absoluteString.contains(\"1519991450-0vywqjh2s7.ap-guangzhou.tencentscf.com\")"),
                      "仅自有云函数源带设备头，GitHub 官方/代理源不得带")

        let and = try Self.source("../../android_app/lib/services/app_update.dart")
        XCTAssertTrue(and.contains("X-Device-Id"), "Android 须上报匿名设备 ID")
        XCTAssertTrue(and.contains("'1519991450-0vywqjh2s7.ap-guangzhou.tencentscf.com'"),
                      "Android 仅对自有云函数源带设备头")
    }

    // MARK: - 3. 云函数摘要 + 去重统计

    func testProxyStoresHashAndExposesDeviceMetrics() throws {
        let fn = try Self.source("../../tingyou-update-proxy/index.js")
        XCTAssertTrue(fn.contains("require('crypto')"), "须引入 crypto 计算摘要")
        XCTAssertTrue(fn.contains("crypto.createHash('sha256')"), "只存 SHA-256 摘要，不存原始 UUID")
        XCTAssertTrue(fn.contains(".slice(0, 16)"), "摘要取 16 位 hex")
        XCTAssertTrue(fn.contains("knownDevices"), "须有累计设备去重集合")
        XCTAssertTrue(fn.contains("dau: daySet.size"), "/stats 须返回 DAU")
        XCTAssertTrue(fn.contains("newDevices:"), "/stats 须返回新增设备数")
        XCTAssertTrue(fn.contains("totalDevices: totalSet.size"), "/stats 须返回累计设备数")
        XCTAssertTrue(fn.contains("recordCall(event && event.deviceId)"), "须从请求接收设备 ID")

        let srv = try Self.source("../../tingyou-update-proxy/server.js")
        XCTAssertTrue(srv.contains("req.headers['x-device-id']"), "server.js 须透传设备头")
        XCTAssertTrue(srv.contains("proxy.main({ path: url, deviceId })"), "须把 deviceId 传给 index.main")
    }

    // MARK: - 4. 版本号

    func testVersionLanding244() throws {
        let yml = try Self.source("project.yml")
        XCTAssertTrue(yml.contains("MARKETING_VERSION: 2.4.4"))
        XCTAssertTrue(yml.contains("CURRENT_PROJECT_VERSION: 113"))
        let plist = try Self.source("tingshu/Info.plist")
        XCTAssertTrue(plist.contains("<string>2.4.4</string>"))
        XCTAssertTrue(plist.contains("<string>113</string>"))
        let pubspec = try Self.source("../../android_app/pubspec.yaml")
        XCTAssertTrue(pubspec.contains("version: 2.4.4+62"))
        let meta = try Self.source("../../android_app/lib/core/app_meta.dart")
        XCTAssertTrue(meta.contains("version = '2.4.4'"))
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
