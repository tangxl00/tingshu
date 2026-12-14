import XCTest
@testable import tingshu

/// v2.3.6 守卫：蜻蜓收费章走网关时，第三方 CDN 第二跳返回 401
///（实测 errorno=2007「用户未购买」）曾被误判为 authInvalid → 清除用户正确的授权码，
/// 导致喜马等其它音源跟着报「尚未设置授权码」。
/// 修复：resolveToCdn 的 401 按「第几跳」区分——第一跳（网关本体）才是授权码问题，
/// 后续跳（CDN）是内容权限问题，用独立 contentUnavailable 表达且不清码。
final class Build105FeatureTests: XCTestCase {

    // MARK: - iOS：401 按跳数区分，后续跳不得判成 authInvalid

    func testIOSGateway401DistinguishesHop() throws {
        let src = try Self.source("tingshu/Services/WuyuGateway.swift")
        // 新错误类型存在
        XCTAssertTrue(src.contains("case contentUnavailable(String)"),
                      "须有独立的内容权限错误，避免误清授权码")
        // 401 分支按 firstHop 区分
        XCTAssertTrue(src.contains("if firstHop {"),
                      "401 处理必须先判断 firstHop")
        XCTAssertTrue(src.contains("throw GatewayError.contentUnavailable"),
                      "后续跳 401 必须抛 contentUnavailable，不得判成 authInvalid")
        // 关键：contentUnavailable 不在 invalidateToken 列表（不清除授权码）
        let invalidates = Self.block(of: "var invalidatesToken: Bool", in: src)
        XCTAssertFalse(invalidates.contains("contentUnavailable"),
                       "内容权限错误绝不能清除用户正确的授权码")
        // 文案须告知用户授权码已保留
        let desc = Self.block(of: "var errorDescription: String?", in: src)
        XCTAssertTrue(desc.contains("授权码已保留"),
                      "提示须明确授权码保留，避免用户反复重贴正确的码")
    }

    // MARK: - Android：同样的按跳区分 + 独立错误类型

    func testAndroidGateway401DistinguishesHop() throws {
        let src = try Self.source("../../android_app/lib/services/wuyu_gateway.dart")
        XCTAssertTrue(src.contains("GatewayException.contentUnavailable(String detail)"),
                      "须有独立的内容权限错误类型")
        XCTAssertTrue(src.contains("if (firstHop) {"),
                      "401 处理必须先判断 firstHop")
        XCTAssertTrue(src.contains("throw GatewayException.contentUnavailable"),
                      "后续跳 401 必须抛 contentUnavailable")
        // contentUnavailable 构造时不得设置 invalidateToken（保持默认 false）
        let ctor = Self.line(of: "GatewayException.contentUnavailable(String detail)", in: src)
        XCTAssertFalse(ctor.contains("invalidateToken: true"),
                       "内容权限错误绝不能清除用户正确的授权码")
    }

    // MARK: - 错误透传：PlaybackRepository / SourceRouter 不得回落或误吞

    func testGatewayErrorsStillPropagate() throws {
        let ios = try Self.source("tingshu/Services/PlaybackRepository.swift")
        // contentUnavailable 走 default 分支透传（只 .resolveFailed 回落付费提示）
        XCTAssertTrue(ios.contains("case .resolveFailed:"),
                      "仅解析失败回落付费提示")
        XCTAssertTrue(ios.contains("default:"),
                      "其余错误（含内容权限/鉴权）须透传 UI")
    }

    // MARK: - 版本落点

    func testVersionLanding() throws {
        let yml = try Self.source("project.yml")
        XCTAssertTrue(yml.contains("MARKETING_VERSION: 2.3.6"))
        XCTAssertTrue(yml.contains("CURRENT_PROJECT_VERSION: 105"))
        let plist = try Self.source("tingshu/Info.plist")
        XCTAssertTrue(plist.contains("<string>2.3.6</string>"))
        XCTAssertTrue(plist.contains("<string>105</string>"))
        let pubspec = try Self.source("../../android_app/pubspec.yaml")
        XCTAssertTrue(pubspec.contains("version: 2.3.6+54"))
        let meta = try Self.source("../../android_app/lib/core/app_meta.dart")
        XCTAssertTrue(meta.contains("version = '2.3.6'"))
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

    /// 取 Swift 计算属性 block（从关键字到下一个顶层 func/var/左花括号配对）。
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

    private static func line(of needle: String, in src: String) -> String {
        for line in src.split(separator: "\n") where line.contains(needle) {
            return String(line)
        }
        return ""
    }
}
