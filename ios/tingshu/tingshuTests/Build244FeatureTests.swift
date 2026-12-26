import XCTest
@testable import tingshu

/// v2.4.7 守卫：
/// 1. 匿名设备标识双端持久化（钥匙串 / 应用私有文件），仅用于 DAU 去重；
/// 2. 仅自有云函数源带 X-Private-Device-Id，GitHub 官方/代理源不带；
/// 3. 云函数只存 SHA-256 摘要，/stats 暴露 dau / newDevices / totalDevices；
/// 4. 版本号 2.4.7 / 116 / 2.4.7+65。
final class Build244FeatureTests: XCTestCase {

    // MARK: - 1. 匿名设备标识（双端）

    func testDeviceIdPersistedBothPlatforms() throws {
        let ios = try Self.source("tingshu/Services/DeviceIdStore.swift")
        XCTAssertTrue(ios.contains("UUID().uuidString"), "iOS 须生成匿名 UUID")
        for marker in ["tingshu.anonymous.device.id", "kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly",
                       "kSecAttrSynchronizable as String: false", "SecItemAdd"] {
            XCTAssertTrue(ios.contains(marker), "须迁移旧标识并仅在本机钥匙串保存")
        }
        XCTAssertFalse(ios.contains("login") && ios.contains("password"),
                       "设备 ID 不得引入登录/密码语义")

        let and = try Self.source("../../android_app/lib/services/device_id.dart")
        XCTAssertTrue(and.contains("Random.secure()"), "Android 须用安全随机源生成 UUID v4")
        XCTAssertTrue(and.contains("prefs.getString(_key)"))
        XCTAssertTrue(and.contains("_storage.invokeMethod<bool>('write'"))
        let native = try Self.source("../../android_app/android/app/src/main/kotlin/dev/pages/tingyou/StatisticsIdentity.kt")
        XCTAssertTrue(native.contains("noBackupFilesDir"))
        XCTAssertTrue(native.contains("context.packageName"))
        XCTAssertFalse(and.contains("login") && and.contains("password"),
                       "设备 ID 不得引入登录/密码语义")
    }

    // MARK: - 2. 请求头仅对自有云函数

    func testDeviceHeaderOnlyForProxy() throws {
        let ios = try Self.source("tingshu/Services/AppUpdate.swift")
        XCTAssertTrue(ios.contains("X-Private-Device-Id"), "iOS 须上报匿名设备 ID")
        XCTAssertTrue(ios.contains("url.scheme?.lowercased() == \"https\""))
        XCTAssertTrue(ios.contains("url.host?.lowercased() == \"1519991450-0vywqjh2s7.ap-guangzhou.tencentscf.com\""))
        XCTAssertTrue(ios.contains("url.absoluteString == apiURLs[0]"))
        let and = try Self.source("../../android_app/lib/services/app_update.dart")
        XCTAssertTrue(and.contains("X-Private-Device-Id"), "Android 须上报匿名设备 ID")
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
        XCTAssertTrue(fn.contains("recordCall(event && event.deviceId, event && event.deviceAlias)"))
        let server = try Self.source("../../tingyou-update-proxy/server.js")
        for header in ["x-private-device-id", "x-private-device-alias"] {
            XCTAssertTrue(server.contains(header))
        }

    }

    // MARK: - 4. 版本号

    func testVersionLanding244() throws {
        let yml = try Self.source("project.yml")
        XCTAssertTrue(yml.contains("MARKETING_VERSION: 2.7.4"))
        XCTAssertTrue(yml.contains("CURRENT_PROJECT_VERSION: 137"))
        let plist = try Self.source("tingshu/Info.plist")
        XCTAssertTrue(plist.contains("<string>2.7.4</string>"))
        XCTAssertTrue(plist.contains("<string>137</string>"))
        let pubspec = try Self.source("../../android_app/pubspec.yaml")
        XCTAssertTrue(pubspec.contains("version: 2.7.4+86"))
        let meta = try Self.source("../../android_app/lib/core/app_meta.dart")
        XCTAssertTrue(meta.contains("version = '2.7.4'"))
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
