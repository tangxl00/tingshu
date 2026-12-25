import XCTest
@testable import tingshu

/// v2.0.5 守卫：三处双端同步修复的源码级锁定。
///
/// 为什么用源码级而非行为级：
/// - 暂停 bug 的根因是「缓存章节点 _resolved 恒为 null 被误判为未加载」，属调用分支
///   选择问题，行为级需真实播放器 + 音频文件，CI 上不稳定；
/// - 进度回退 bug 的根因是「切章后新章未立即落历史」，同样的写历史链路已被
///   Build55/Build59 行为级守卫覆盖，此处只锁「新章立即落一条」这一接线点；
/// - 缓存清理模块的存在与位置用源码形态锁定，防止单端遗漏。
///
/// 三条断言全部读生产源码，不构建 AVFoundation / SwiftData 对象，零崩溃风险。
final class Build60CacheAndResumeTests: XCTestCase {

    /// 1) Android 暂停：togglePlayPause / resume 不得再用 `_resolved == null` 判未加载
    ///    （缓存章节点它恒为 null，会把暂停误变成重开本章）；只能因播放错误才重载。
    func testAndroidPauseDoesNotReopenCachedChapter() throws {
        let src = try Self.loadSource("../../android_app/lib/ios_style/playback_manager.dart")
        let code = Self.codeOnly(src)
        XCTAssertFalse(code.contains("if (_resolved == null || _playbackError != null)"),
                       "Android 暂停/继续不得再用 _resolved == null 判未加载——缓存章节点它恒为 null，会把暂停误判为重新装载并从头播放")
        XCTAssertTrue(code.contains("if (_player.state.playing) {"),
                      "Android togglePlayPause 须以播放器真实状态为准，避免 _isPlaying 与底层不同步")
        // 暂停立即落盘（对齐 iOS pause() 的 force 落历史）
        XCTAssertTrue(code.contains("await flushProgress();"),
                      "Android 暂停分支须立即落盘历史，保住最后收听位置")
    }

    /// 2) Android 切章进度：playChapterAt 在 open 成功后立即 flushProgress，
    ///    且先把 _positionMs 对齐到起播点（否则会把上一章位置写成新章进度）。
    func testAndroidChapterSwitchPersistsNewChapterImmediately() throws {
        let src = try Self.loadSource("../../android_app/lib/ios_style/playback_manager.dart")
        let fn = Self.functionBody(src, named: "playChapterAt")
        XCTAssertFalse(fn.isEmpty, "须能定位 playChapterAt 函数体")
        XCTAssertTrue(fn.contains("_positionMs = resumeMs"),
                      "切章须先把 _positionMs 对齐到本次起播点，避免异步 seek 未回传时把上一章位置写成新章进度")
        XCTAssertTrue(fn.contains("await flushProgress()"),
                      "切章 open 后须立即落一条新章起点历史，否则 5s 节流窗口内退出会回退到上一章")
    }

    /// 3) 缓存清理模块：双端均须存在，且插在「音源」与「版本」之间。
    func testCacheCleanerModuleExistsOnBothPlatforms() throws {
        let iosMine = try Self.loadSource("tingshu/UI/Mine/MineScreen.swift")
        let andMine = try Self.loadSource("../../android_app/lib/ios_style/mine_screen.dart")
        // v2.4.8：缓存入口并入「常用」组，不再是独立 Section
        XCTAssertTrue(iosMine.contains("Section(\"常用\")"),
                      "iOS「我的」页须有常用 Section")
        XCTAssertTrue(iosMine.contains("Label(\"清理缓存\""))
        XCTAssertTrue(andMine.contains("Text('常用',"))
        XCTAssertTrue(andMine.contains("Text('清理缓存')"))
        // v2.4.8：分组压为「常用 → 关于」；数据区三列卡在两组之前
        XCTAssertTrue(Self.order(iosMine, ["Section(\"听书数据\")", "Section(\"常用\")", "Section(\"关于\")"]),
                      "iOS 分组顺序须为 听书数据 → 常用 → 关于")
        XCTAssertTrue(Self.order(andMine, ["Text('听书数据'", "Text('常用',", "Text('关于',"]),
                      "Android 分组顺序须为 听书数据 → 常用 → 关于")
        // 清理服务实现存在
        _ = try Self.loadSource("tingshu/Services/CacheCleaner.swift")
        _ = try Self.loadSource("../../android_app/lib/ios_style/cache_cleaner.dart")
    }

    // MARK: - 工具

    private static func loadSource(_ rel: String) throws -> String {
        let testDir = (#filePath as NSString).deletingLastPathComponent
        let projectDir = (testDir as NSString).deletingLastPathComponent
        let path = projectDir + "/" + rel
        guard FileManager.default.fileExists(atPath: path) else {
            XCTFail("\(rel) 不存在：\(path)——路径布局变化时请同步修正本测试")
            throw NSError(domain: "TestSourceMissing", code: 1)
        }
        guard let src = try? String(contentsOfFile: path, encoding: .utf8) else {
            XCTFail("\(rel) 不可读：\(path)")
            throw NSError(domain: "TestSourceUnreadable", code: 2)
        }
        return src
    }

    /// 剔除整行注释。
    private static func codeOnly(_ src: String) -> String {
        src.split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.hasPrefix("//") }
            .joined(separator: "\n")
    }

    /// 按大括号配平提取函数体（用于缩小断言范围，避免误命中其它方法）。
    private static func functionBody(_ src: String, named name: String) -> String {
        guard let range = src.range(of: "Future<void> " + name + "(") else { return "" }
        guard let open = src[range.lowerBound...].range(of: "async {")?.upperBound else { return "" }
        var depth = 1
        var i = open
        while i < src.endIndex {
            if src[i] == "{" { depth += 1 }
            if src[i] == "}" {
                depth -= 1
                if depth == 0 {
                    return String(src[open...i])
                }
            }
            i = src.index(after: i)
        }
        return ""
    }

    /// 检查片段按给定顺序出现。
    private static func order(_ src: String, _ parts: [String]) -> Bool {
        var cursor = src.startIndex
        for part in parts {
            guard let found = src[cursor...].range(of: part) else { return false }
            cursor = found.upperBound
        }
        return true
    }
}
