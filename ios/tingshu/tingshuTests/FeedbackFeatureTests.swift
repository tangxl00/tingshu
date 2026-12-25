import XCTest
@testable import tingshu

/// v2.0.7 守卫：软件名固定「听书」、双端建议反馈同源、工程名统一但
/// bundle id 与 IPA 资产名保持原样，确保覆盖升级与检查更新不受影响。
final class FeedbackFeatureTests: XCTestCase {

    func testFeedbackEntryExistsOnBothPlatforms() throws {
        let iosMine = try Self.source("tingshu/UI/Mine/MineScreen.swift")
        XCTAssertTrue(iosMine.contains("建议反馈"), "iOS 我的页必须有建议反馈入口")
        XCTAssertTrue(iosMine.contains("FeedbackService.send"), "iOS 必须发送反馈")

        let andMine = try Self.source("../../android_app/lib/ios_style/mine_screen.dart")
        XCTAssertTrue(andMine.contains("建议反馈"), "Android 我的页必须有建议反馈入口")
        XCTAssertTrue(andMine.contains("FeedbackService.send"), "Android 必须发送反馈")
    }

    func testFeedbackCredentialsMatchOnBothPlatforms() throws {
        let iosService = try Self.source("tingshu/Services/FeedbackService.swift")
        let andService = try Self.source("../../android_app/lib/services/feedback_service.dart")
        for needle in ["9207609550:AAGnlsQZD34_KdEwcnro7j26Zd9dLuUiiEw", "5832294036"] {
            XCTAssertTrue(iosService.contains(needle), "iOS 反馈通道缺失 \(needle)")
            XCTAssertTrue(andService.contains(needle), "Android 反馈通道缺失 \(needle)")
        }
    }

    func testAppNameRemainsTingshuOnBothPlatforms() throws {
        let yml = try Self.source("project.yml")
        XCTAssertTrue(yml.contains("CFBundleDisplayName: 听书"),
                      "XcodeGen 配置必须固定显示名为听书")
        let plist = try Self.source("tingshu/Info.plist")
        XCTAssertTrue(plist.contains("<string>听书</string>"), "iOS 显示名必须固定为听书")
        let manifest = try Self.source("../../android_app/android/app/src/main/AndroidManifest.xml")
        let gradle = try Self.source("../../android_app/android/app/build.gradle.kts")
        XCTAssertTrue(manifest.contains("android:label=\"${appLabel}\""))
        XCTAssertTrue(gradle.contains("manifestPlaceholders[\"appLabel\"] = if (preview) \"听书预览\" else \"听书\""))
    }

    func testProjectRenamedButBundleAndIPAAssetStable() throws {
        let yml = try Self.source("project.yml")
        XCTAssertTrue(yml.contains("name: tingshu"), "XcodeGen 工程名必须是 tingshu")
        XCTAssertTrue(yml.contains("PRODUCT_BUNDLE_IDENTIFIER: com.tingyou.app.ios"),
                      "bundle id 必须保持 com.tingyou.app.ios 以覆盖升级")
        let workflow = try Self.source("../../.github/workflows/ios.yml")
        XCTAssertTrue(workflow.contains("SCHEME: tingshu"), "CI scheme 必须同步为 tingshu")
        XCTAssertTrue(workflow.contains("IPA_NAME=\"TingYou-unsigned-${MARKETING_VERSION}-${BUILD_VERSION}.ipa\""),
                      "IPA 资产名前缀必须保持 TingYou-unsigned")
    }

    private static func source(_ rel: String) throws -> String {
        let fileURL = URL(fileURLWithPath: #filePath)
        let root = fileURL
            .deletingLastPathComponent()   // tingshuTests
            .deletingLastPathComponent()   // tingshu (project dir)
        let target = root.appendingPathComponent(rel)
        return try String(contentsOf: target, encoding: .utf8)
    }
}
