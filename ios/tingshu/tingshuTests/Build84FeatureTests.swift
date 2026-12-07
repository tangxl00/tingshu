import XCTest
@testable import tingshu

/// v2.1.7 守卫：修复 iOS 蜻蜓FM 付费章节的错误提示。
/// 旧行为：PaidError 经 AVPlayer 改写成 AVFoundationErrorDomain -11800，
/// 并叠加对所有音源通用的「B站取证」标签，用户看到误导性「播放失败」。
/// 新行为：loader 层识别 PaidError 后直接置人话提示，statusObserver 优先消费，
/// 不再拼装 AVFoundation 诊断。Android 端付费提示已正确，源码不变。
/// 版本号 2.1.7 / build 85 / Android build 34。
final class Build84FeatureTests: XCTestCase {

    // MARK: - iOS 付费错误拦截

    func testIOSLoaderCatchesPaidErrorBeforeAVPlayer() throws {
        let src = try Self.source("tingshu/Playback/PlaybackManager.swift")
        XCTAssertTrue(src.contains("paidErrorNotice"),
                      "须有付费错误专用槽，避免污染通用诊断槽")
        XCTAssertTrue(src.contains("recordPaidError"),
                      "loader catch 须记录付费人话提示")
        XCTAssertTrue(src.contains("takePaidErrorNotice"),
                      "statusObserver 须能消费付费提示")
        XCTAssertTrue(src.contains("catch let paid as QingtingAdapter.PaidError"),
                      "loader catch 须显式识别 PaidError")
        XCTAssertTrue(src.contains("let notice = paid.localizedDescription"),
                      "须用 PaidError 的 localizedDescription 作为提示文案")
        XCTAssertTrue(src.contains("box.request.finishLoading(with: URLError(.cancelled))"),
                      "须用 cancelled 收尾 loadingRequest，避免 AVPlayer 二次报 -11800")
    }

    func testIOSPaidNoticeTakesPriorityOverAVFoundationDiagnostic() throws {
        let src = try Self.source("tingshu/Playback/PlaybackManager.swift")
        guard let paid = src.range(of: "if let paidNotice = self?.takePaidErrorNotice()"),
              let diag = src.range(of: "let fullMessage = message + (diagnostic.isEmpty") else {
            return XCTFail("付费优先分支或诊断拼装分支缺失")
        }
        let paidPos = src.distance(from: src.startIndex, to: paid.lowerBound)
        let diagPos = src.distance(from: src.startIndex, to: diag.lowerBound)
        XCTAssertLessThan(paidPos, diagPos,
                          "付费提示消费必须位于 AVFoundation 诊断拼装之前，否则 -11800 会覆盖人话提示")
        let snippet = String(src[paid.lowerBound..<diag.lowerBound])
        XCTAssertTrue(snippet.contains("return"),
                      "付费分支须 return，跳过拼装含「B站取证」标签的诊断文案")
        XCTAssertTrue(snippet.contains("playbackError = paidNotice"),
                      "付费分支须直接置人话提示")
    }

    func testIOSPaidNoticeClearedOnChapterSwitch() throws {
        let src = try Self.source("tingshu/Playback/PlaybackManager.swift")
        guard let start = src.range(of: "private func clearLoaderFailureRecord()") else {
            return XCTFail("清槽函数缺失")
        }
        let tail = String(src[start.lowerBound...].prefix(500))
        XCTAssertTrue(tail.contains("paidErrorNotice = nil"),
                      "切章/重试须清空付费提示槽，防上一章提示误报进新章")
    }

    // MARK: - 双端付费文案一致

    func testPaidNoticeTextMatchesBothPlatforms() throws {
        let phrase = "为蜻蜓FM付费内容，请到蜻蜓FM App 内收听"
        let ios = try Self.source("tingshu/Services/QingtingAdapter.swift")
        let android = try Self.source("../../android_app/lib/ios_style/qingting_api.dart")
        XCTAssertTrue(ios.contains(phrase), "iOS 付费文案须为明确人话提示")
        XCTAssertTrue(android.contains(phrase), "Android 付费文案须与 iOS 一致")
        XCTAssertTrue(android.contains("QingtingPaidException"),
                      "Android 须继续抛付费异常，不绕过付费墙")
        XCTAssertTrue(ios.contains("if isPaid { throw PaidError(title: programTitle) }"),
                      "iOS 须继续抛付费错误，不绕过付费墙")
    }

    // MARK: - 版本落点（可被 bump_version.py 自动替换）

    func testVersionLanding() throws {
        let plist = try Self.source("tingshu/Info.plist")
        XCTAssertTrue(plist.contains("<string>2.1.7</string>"))
        XCTAssertTrue(plist.contains("<string>85</string>"))
        let pubspec = try Self.source("../../android_app/pubspec.yaml")
        XCTAssertTrue(pubspec.contains("version: 2.1.7+34"))
    }

    // MARK: - 诊断（Xcode 26 源码断言失败定位，临时）

    func testDiagnosticSourceParsing() throws {
        let src = try Self.source("tingshu/Playback/PlaybackManager.swift")
        let code = src.split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.hasPrefix("//") }
            .joined(separator: "\n")
        print("DIAG srcLen=\(src.count) codeLen=\(code.count) hasCR=\(src.contains("\r"))")
        print("DIAG listenMs=\(code.contains("@ObservationIgnored private var listenStartMs"))")
        print("DIAG gate=\(code.components(separatedBy: "guard !historyWriteSuppressed").count - 1)")
        print("DIAG rebuildCall=\(code.contains("self?.rebuildForMirrorRetry()"))")
        print("DIAG itemGuard=\(code.contains("item === self?.player.currentItem {"))")
        print("DIAG finishedGuard=\(code.contains("finished === self?.player.currentItem"))")
    }

    // MARK: - Helper

    private static func source(_ rel: String) throws -> String {
        let fileURL = URL(fileURLWithPath: #filePath)
        let root = fileURL
            .deletingLastPathComponent()   // tingshuTests
            .deletingLastPathComponent()   // tingshu (project dir)
        let target = root.appendingPathComponent(rel)
        return try String(contentsOf: target, encoding: .utf8)
    }
}
