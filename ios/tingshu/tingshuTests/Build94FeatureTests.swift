import XCTest
@testable import tingshu

/// 历史 build 94 守卫 + v2.3.9 适配（双端同步）：
/// 1. 启动/回前台不主动弹更新弹窗，仅写「我的」红点；用户主动点检查更新才弹面板；
/// 2. 蜻蜓 wuyu_qingting 分类 source 不得被接口 URL 覆盖（章节 -1002 根因，代码保留）；
/// 3. 喜马拉雅章节并发分页 + 不透出 cancelled；B站取证诊断限定 B站音源；
/// 4. 音源管理改用听友FM teller 分离源，备注为空且不再出现唔语链路文案；
/// 5. 版本落点 2.3.9 / build 108 / Android 2.3.9+57。
final class Build94FeatureTests: XCTestCase {

    // MARK: - 问题 1：启动不主动弹窗

    func testIOSLaunchDoesNotPromptUpdate() throws {
        let src = try Self.source("tingshu/UI/ContentView.swift")
        XCTAssertFalse(src.contains("launchUpdateInfo"),
                       "不得持有启动弹窗状态")
        XCTAssertFalse(src.contains("launchUpdateDialog"),
                       "启动不得渲染更新覆盖层")
        XCTAssertTrue(src.contains("_ = await AppUpdate.autoCheckOnLaunch()"),
                      "冷启动仍须触发检测以写红点")
        XCTAssertTrue(src.contains("_ = await AppUpdate.autoCheckOnForeground()"),
                      "回前台仍须触发检测以写红点")
        XCTAssertTrue(src.contains("hasUpdateBadge"),
                      "须保留「我的」Tab 红点")
    }

    func testIOSManualCheckStillShowsDialog() throws {
        let src = try Self.source("tingshu/UI/Mine/MineScreen.swift")
        XCTAssertTrue(src.contains("检查更新"))
        XCTAssertTrue(src.contains("updateDialog"),
                      "主动点检查更新后才渲染面板")
    }

    func testAndroidLaunchDoesNotPromptUpdate() throws {
        let src = try Self.source("../../android_app/lib/ios_style/app.dart")
        XCTAssertFalse(src.contains("launchUpdateResult"),
                       "不得写启动弹窗广播")
        XCTAssertFalse(src.contains("showDialog<void>"),
                       "启动不得主动弹窗")
        XCTAssertTrue(src.contains("unawaited(AutoUpdateChecker.instance.autoCheckOnLaunch())"),
                      "冷启动仍须触发检测")
        // 红点监听保留
        XCTAssertTrue(src.contains("availableVersion.addListener"),
                      "须保留更新标记监听以驱动红点")
    }

    // MARK: - 问题 2：蜻蜓分类 source 字段

    func testQingtingCategorySourceNotShadowed() throws {
        let src = try Self.source("tingshu/Services/QingtingAdapter.swift")
        XCTAssertTrue(src.contains("for endpoint in jsonSources"),
                      "循环变量须改名 endpoint，不得遮蔽函数参数 source")
        XCTAssertTrue(src.contains("sourceId: source"),
                      "分类专辑 sourceId 必须传函数参数（wuyu_qingting），不得写接口 URL")
        XCTAssertFalse(src.contains("for source in jsonSources"),
                       "禁止循环变量遮蔽 source 参数")
    }

    func testAndroidQingtingCategoryUsesSourceField() throws {
        let src = try Self.source("../../android_app/lib/ios_style/qingting_api.dart")
        XCTAssertTrue(src.contains("source: _source"),
                      "Android 分类专辑 source 须用 _source（无遮蔽 bug）")
    }

    // MARK: - 问题 3：喜马拉雅章节与诊断串台

    func testXimalayaChaptersConcurrentAndNoCancelledLeak() throws {
        let xima = try Self.source("tingshu/Services/XimalayaAdapter.swift")
        XCTAssertTrue(xima.contains("chaptersConcurrency"),
                      "须有并发分页上限")
        XCTAssertTrue(xima.contains("withTaskGroup"),
                      "首页拿 total 后须并发拉剩余页，消除串行缓慢")
        XCTAssertFalse(xima.contains("while page <= chaptersMaxPages"),
                       "不得保留纯串行分页")

        let album = try Self.source("tingshu/UI/Album/AlbumScreen.swift")
        XCTAssertTrue(album.contains("Task { await loadChapters() }"),
                      "章节加载须脱离视图 .task 取消传播")
        XCTAssertTrue(album.contains("urlError.code == .cancelled"),
                      "须识别 cancelled 并给人话提示")
        XCTAssertTrue(album.contains("章节加载失败：\\(error.localizedDescription)"),
                      "仍须保留一般错误的本地化描述分支")

        let android = try Self.source("../../android_app/lib/ios_style/ximalaya_api.dart")
        XCTAssertTrue(android.contains("chaptersConcurrency"),
                      "Android 须同步并发分页")
        XCTAssertTrue(android.contains("Future.wait"),
                      "Android 并发分页须用 Future.wait")
    }

    func testBiliDiagnosticTagOnlyForBiliSource() throws {
        let src = try Self.source("tingshu/Playback/PlaybackManager.swift")
        let tag = "B站取证：截图反馈此段"
        XCTAssertTrue(src.contains(tag),
                      "B站取证标签仍保留供 B站排障")
        // 两处插入都必须带音源判断
        let occurrences = src.components(separatedBy: "diagnostic.insert(\"" + tag + "\"").count - 1
        XCTAssertEqual(occurrences, 2, "应有两处条件插入")
        XCTAssertTrue(src.contains("failedSource == SourceRegistry.BILI"),
                      ".failed 分支须限定 B站音源")
        XCTAssertTrue(src.contains("currentAlbum?.source == SourceRegistry.BILI"),
                      "watchdog 分支须限定 B站音源")
    }

    // MARK: - 问题 4：音源管理备注

    func testQingtingManageNoteRemoved() throws {
        let ios = try Self.source("tingshu/UI/Mine/SourceManageScreen.swift")
        XCTAssertTrue(ios.contains(
            "Row(id: SourceRegistry.QINGTING, name: \"蜻蜓FM\", note: \"无VIP破解\")"),
                      "iOS 蜻蜓FM 备注须标注无VIP破解")
        XCTAssertFalse(ios.contains("Row(id: SourceRegistry.WUYU_QINGTING"),
                      "唔语解析蜻蜓FM 已从音源管理移除")
        XCTAssertFalse(ios.contains("唔语链路"))

        let android = try Self.source("../../android_app/lib/ios_style/source_manage_screen.dart")
        XCTAssertTrue(android.contains(
            "id: SourceRegistry.qingting, name: '蜻蜓FM', note: '无VIP破解'"),
                      "Android 蜻蜓FM 备注须标注无VIP破解")
        XCTAssertFalse(android.contains("(id: SourceRegistry.wuyuQingting"),
                      "唔语解析蜻蜓FM 已从音源管理移除")
        XCTAssertFalse(android.contains("唔语链路"))
    }

    // MARK: - 版本

    func testVersionBumpTo239() throws {
        let yml = try Self.source("project.yml")
        XCTAssertTrue(yml.contains("MARKETING_VERSION: 2.4.5"))
        XCTAssertTrue(yml.contains("CURRENT_PROJECT_VERSION: 114"))
        let plist = try Self.source("tingshu/Info.plist")
        XCTAssertTrue(plist.contains("<string>2.4.5</string>"))
        XCTAssertTrue(plist.contains("<string>114</string>"))
        let pubspec = try Self.source("../../android_app/pubspec.yaml")
        XCTAssertTrue(pubspec.contains("version: 2.4.5+63"))
        let meta = try Self.source("../../android_app/lib/core/app_meta.dart")
        XCTAssertTrue(meta.contains("version = '2.4.5'"))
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
