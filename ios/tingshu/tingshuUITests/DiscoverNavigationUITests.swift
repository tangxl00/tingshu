import XCTest

/// build 42 · 任务一 + build 43 · 判据升级：XCUITest 真实点击六用例。
///
/// build 42 CI（run 40454528757，iOS 26.2 模拟器）证据链已闭合：
/// A/B/D 失败（单击/键盘弹起点行均不导航）· C 失败（容器手势覆盖空洞）·
/// F 语义反转（title.exists || navBars.count>0 平凡真——双击也不导航）·
/// E 对照真实通过（「我的→音源管理」push 正常，全局 NavigationLink 健康）。
/// 结论：任何容器级 tap 手势挂在包住 List 的祖先上都会杀死行 NavigationLink
/// 激活——build 43 已删除容器手势，收焦拆三路（滚动/空白小视图/导航自带）。
///
/// build 43 最终判据：A/B/C 转绿（真实点击导航恢复 + 空白收键），
/// E/F/D 保持绿（F 断言已修正为严格形态，无平凡真）。
/// 口径注意：CI 模拟器 iOS 26.2 + deployment target 17；用户真机 iOS 版本
/// 未知——若 CI 全过而用户真机失败，结论为版本相关行为（届时向用户要设备版本）。
///
/// build 104 · CI 提速（P1）：8 个用例按「共享 launch + 同页面重置」合并为 4 组。
/// 原先每个方法各自 app.launch() 并重建 automation session（实测 8 次 × ~10-17s
/// = 103s）；合并后每组只 launch 一次，组内用点「发现」tab / 收键盘做轻量重置。
/// 场景与断言一条不少——原 A/B/C/D/E/F/G/H 的方法名标识保留在组名与注释中，
/// 尤其 A/B/H（build 48 焦点驱动导航的真实点击守卫）保持独立可辨识。
final class DiscoverNavigationUITests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    /// 2.7.1 默认进入书架，先切换到发现再等待网络推荐书籍。
    private func launchAndDiscoverRow(_ app: XCUIApplication) -> XCUIElement {
        app.launchDiscover()
        let row = app.descendants(matching: .any)
            .matching(identifier: "discover_album_row_0").firstMatch
        let ok = row.waitForExistence(timeout: 25)
        XCTAssertTrue(ok, "发现页推荐列表 25 秒内未出现（模拟器网络不可用或榜单加载失败）——点击复现无法执行，先排查 CI 出网")
        return row
    }

    /// 组内重置：从详情页/播放器回到发现页干净列表（不 terminate app，
    /// 避免重建 automation session——这正是 P1 的省时点）。
    private func backToDiscover(_ app: XCUIApplication) -> XCUIElement {
        if app.tabBars.buttons["发现"].exists {
            app.tabBars.buttons["发现"].tap()
        }
        let row = app.descendants(matching: .any)
            .matching(identifier: "discover_album_row_0").firstMatch
        let ok = row.waitForExistence(timeout: 10)
        XCTAssertTrue(ok, "组内重置失败：回发现页后推荐列表 10s 未出现")
        return row
    }

    /// AlbumScreen 特征元素（专辑标题，DiscoverScreen 行推入后的判据）
    private func albumTitleElement(_ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)
            .matching(identifier: "album_screen_title").firstMatch
    }

    /// 发现页搜索框（本页唯一 TextField，已挂 discover_search_field 标识）
    private func searchField(_ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)
            .matching(identifier: "discover_search_field").firstMatch
    }

    /// 轮询等键盘消失（dismiss 是异步的，最多等 seconds 秒）
    private func keyboardGone(_ app: XCUIApplication, within seconds: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while app.keyboards.firstMatch.exists && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return !app.keyboards.firstMatch.exists
    }

    // MARK: - 组 1：导航基本盘（原 A 冷启动 / D 单击 triage / F 双击）

    /// A（冷启动复现·决定性场景）必须是本组第一个动作，保留其冷启动语义：
    /// 键盘从未弹起、无焦点状态——直接点推荐书行，断言推入 AlbumScreen。
    /// build 42 CI 失败（59.2s），build 43 删除容器手势后应转绿。
    /// D（单击 triage）：单行点击后等 5s 断言 AlbumScreen，失败附加视图树快照。
    /// F（双击实验·严格断言）：同一行最多点两次，首击 1s 未导航才补第二击。
    func testNavigationColdStartSingleAndDoubleTap_ADF() {
        let app = XCUIApplication()

        // —— 原 A：冷启动直接点推荐行（决定性判据，必须第一个执行）——
        var row = launchAndDiscoverRow(app)
        row.tap()
        XCTAssertTrue(albumTitleElement(app).waitForExistence(timeout: 3),
                      "用例 A 失败：冷启动直接点推荐书未推入 AlbumScreen（失败截图即运行时证据）")

        // —— 原 D：单击 + 视图树 triage ——
        row = backToDiscover(app)
        row.tap()
        let title = albumTitleElement(app)
        let ok = title.waitForExistence(timeout: 5)
        if !ok {
            let attachment = XCTAttachment(string: app.debugDescription)
            attachment.name = "view_tree_after_single_tap"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        XCTAssertTrue(ok,
                      "用例 D 失败：单击行后 5 秒 AlbumScreen 未出现（视图树快照已附加，见失败附件）")

        // —— 原 F：双击严格断言（修正平凡真，仅判 album_screen_title）——
        row = backToDiscover(app)
        row.tap()
        if !albumTitleElement(app).waitForExistence(timeout: 1) {
            row.tap()
        }
        XCTAssertTrue(albumTitleElement(app).waitForExistence(timeout: 3),
                      "用例 F 失败：双击行后 AlbumScreen 未出现——严格断言（无平凡真），首击与次击均未激活导航")
    }

    // MARK: - 组 2：键盘态点行导航（原 B 输入abc / H 聚焦不输入）

    /// B：点搜索框弹键盘 → 输入 abc（不提交，searchMode 仍 false，书库列表仍在屏）
    /// → 点书行 → 断言导航 + 键盘收起。
    /// H（build 48 焦点驱动守卫）：点搜索框弹键盘（历史区因聚焦出现，列表下移）
    /// → 不输入 → 点书行 → 断言推入 AlbumScreen。b41 真机回归（点书无反应）
    /// 根因正是焦点翻转引发全 body 重渲染丢弃行激活；b48 把焦点读写隔离进叶子
    /// 视图后，本场景是这条路径的真实点击判据。
    func testKeyboardUpTapRowNavigatesAndDismisses_BH() {
        let app = XCUIApplication()
        _ = launchAndDiscoverRow(app)

        // —— 原 B：键盘弹起 + 输入 abc + 点行 ——
        var field = searchField(app)
        field.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 3),
                      "点击搜索框后键盘未弹起——用例 B 前置失败")
        field.typeText("abc")
        var row = app.descendants(matching: .any)
            .matching(identifier: "discover_album_row_0").firstMatch
        row.tap()
        XCTAssertTrue(albumTitleElement(app).waitForExistence(timeout: 3),
                      "用例 B 失败：键盘弹起时点书未推入 AlbumScreen——与用户真机现象一致")
        XCTAssertTrue(keyboardGone(app, within: 2), "用例 B：导航发生后键盘未收起")

        // —— 原 H：聚焦（不输入）+ 点行，build 48 焦点驱动守卫 ——
        row = backToDiscover(app)
        field = searchField(app)
        field.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 3),
                      "点击搜索框后键盘未弹起——用例 H 前置失败")
        if !row.isHittable {
            app.swipeUp()
        }
        row.tap()
        XCTAssertTrue(albumTitleElement(app).waitForExistence(timeout: 3),
                      "用例 H 失败：聚焦态下点书未推入 AlbumScreen（build 48 需求 1：失焦隐藏历史区的布局位移不得打断行导航激活）")
    }

    // MARK: - 组 3：非列表区域收键盘（原 C 分类标签 / G 搜索栏上方空白）

    /// C：点搜索框弹键盘 → 点分类标签栏里的分类标签（默认源首项「推荐」，
    /// List 行之外的非交互区域）→ 断言键盘收起。build 45 起收焦统一走
    /// window 级 recognizer（全局兜底），本场景仍是真机对齐判据。
    /// G（build 44 反馈 1 补覆盖）：点搜索框弹键盘 → 点搜索栏上方空白
    /// （搜索栏外层 .padding(.vertical, 8) 区）→ 断言键盘收起。坐标取搜索框
    /// 上沿上方 10pt，顶部安全区兜底。
    func testNonListTapDismissesKeyboard_CG() {
        let app = XCUIApplication()
        _ = launchAndDiscoverRow(app)

        // —— 原 C：点分类标签收键盘 ——
        let categoryTag = app.buttons["推荐"]
        XCTAssertTrue(categoryTag.waitForExistence(timeout: 3),
                      "分类标签未出现——发现页结构与预期不符")
        var field = searchField(app)
        field.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 3),
                      "点击搜索框后键盘未弹起——用例 C 前置失败")
        categoryTag.tap()
        XCTAssertTrue(keyboardGone(app, within: 2),
                      "用例 C 失败：点分类标签键盘不收——收焦未生效")

        // —— 原 G：点搜索栏上方空白收键盘 ——
        // 必须重新 launch：同一 session 内 UITextField 失焦后立即再 tap，
        // 模拟器不会重新 becomeFirstResponder（P1 合并 CG 后的实测回归）。
        _ = launchAndDiscoverRow(app)
        field = searchField(app)
        XCTAssertTrue(field.waitForExistence(timeout: 3), "搜索框未出现——用例 G 前置失败")
        field.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 3),
                      "点击搜索框后键盘未弹起——用例 G 前置失败")
        let f = field.frame
        let dy = max(f.minY - 10, f.minY > 0 ? 2 : 0)
        let coord = app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0))
            .withOffset(CGVector(dx: f.midX, dy: dy))
        coord.tap()
        XCTAssertTrue(keyboardGone(app, within: 2),
                      "用例 G 失败：点搜索栏上方空白键盘不收——搜索栏容器收焦挂点未覆盖 padding 留白区")
    }

    func testShelfFirstTabsAndListeningHistory() {
        let app = XCUIApplication()
        app.launchAfterSplash()
        let tabs = app.tabBars.buttons
        let ordered = ["书架", "发现", "热榜", "我的"]
        for label in ordered {
            XCTAssertTrue(tabs[label].waitForExistence(timeout: 5), label)
        }
        XCTAssertFalse(tabs["首页"].exists)
        XCTAssertTrue(tabs["书架"].isSelected)
        for (left, right) in zip(ordered, ordered.dropFirst()) {
            XCTAssertLessThan(tabs[left].frame.midX, tabs[right].frame.midX)
        }
        let manage = app.buttons["管理"]
        XCTAssertTrue(manage.waitForExistence(timeout: 5))
        XCTAssertFalse(app.navigationBars.buttons["更多"].exists)
        XCTAssertFalse(app.navigationBars.staticTexts["书架"].exists)
        XCTAssertFalse(app.segmentedControls.firstMatch.exists)
        manage.tap()
        XCTAssertTrue(app.staticTexts["书架排列"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["书籍排序"].exists)
        for option in ["列表", "宫格", "时间", "名字"] {
            XCTAssertTrue(app.segmentedControls.buttons[option].exists, option)
        }
        XCTAssertFalse(app.buttons["删除"].exists)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.22)).tap()
        XCTAssertTrue(app.staticTexts["书架排列"].waitForNonExistence(timeout: 5))
        for removed in ["全部", "最近收听", "添加时间", "导入书籍", "外部导入"] {
            XCTAssertFalse(app.buttons[removed].exists, removed)
        }
        tabs["发现"].tap()
        XCTAssertTrue(searchField(app).waitForExistence(timeout: 5))
        XCTAssertFalse(app.navigationBars.firstMatch.exists, "发现页不应保留空标题栏")
        XCTAssertFalse(app.buttons["热播榜"].exists)
        tabs["热榜"].tap()
        for rank in ["热播榜", "上升榜", "完本榜", "追更榜"] {
            XCTAssertTrue(app.segmentedControls.buttons[rank].waitForExistence(timeout: 5), rank)
        }
        XCTAssertFalse(app.navigationBars.firstMatch.exists, "热榜页不应保留空标题栏")
        tabs["我的"].tap()
        let settings = app.buttons["mine_player_settings"]
        let history = app.buttons["mine_history"]
        let startup = app.descendants(matching: .any).matching(identifier: "mine_startup").firstMatch
        XCTAssertTrue(history.waitForExistence(timeout: 5))
        XCTAssertFalse(app.navigationBars.firstMatch.exists, "我的页不应保留空标题栏")
        XCTAssertFalse(settings.exists)
        XCTAssertTrue(history.label.contains("听书历史"))
        XCTAssertTrue(startup.exists)
        XCTAssertLessThan(history.frame.midY, startup.frame.midY)
        XCTAssertFalse(app.buttons["备份与同步"].exists)
        history.tap()
        let nav = app.navigationBars["听书历史"]
        XCTAssertTrue(nav.waitForExistence(timeout: 5))
        nav.buttons.element(boundBy: 0).tap()
        XCTAssertFalse(settings.exists)
        tabs["书架"].tap()
        XCTAssertTrue(app.buttons["管理"].waitForExistence(timeout: 5))
    }

    // MARK: - 组 4：全局导航健康对照（原 E 我的→音源管理）

    /// E（对照·全局导航健康）：「我的」tab → 音源管理 push → 断言源列表出现
    /// （「B站」；build 45 · 反馈 3 悦听下架后源行已摘除）。该页面链路无容器
    /// 手势——build 42 CI 真实通过，证明全局 NavigationLink 健康、问题为发现页特有。
    func testMineTabSourceManageNavigationWorks_E() {
        let app = XCUIApplication()
        app.launch()
        // 开屏覆盖层（splash_step）结束前 Tab 点击无效，先等它消失再进「我的」
        let splash = app.descendants(matching: .any)
            .matching(identifier: "splash_step").firstMatch
        if splash.exists {
            _ = splash.waitForNonExistence(timeout: 8)
        }
        let mineTab = app.tabBars.buttons["我的"]
        XCTAssertTrue(mineTab.waitForExistence(timeout: 5), "「我的」Tab 未出现")
        mineTab.tap()
        let entry = app.staticTexts["音源管理"]
        XCTAssertTrue(entry.waitForExistence(timeout: 5),
                      "「我的」页音源管理入口未出现——用例前置失败")
        entry.tap()
        for name in ["听友", "蜻蜓"] {
            XCTAssertTrue(app.staticTexts[name].waitForExistence(timeout: 5), name)
        }
        XCTAssertTrue(app.staticTexts["B站"].waitForExistence(timeout: 5),
                      "用例 E 失败：「我的→音源管理」push 异常——全局 NavigationLink 出现回归")
    }
}

extension XCUIApplication {
    func launchAfterSplash() {
        launch()
        let splash = descendants(matching: .any).matching(identifier: "splash_step").firstMatch
        if splash.exists { XCTAssertTrue(splash.waitForNonExistence(timeout: 10)) }
        XCTAssertTrue(tabBars.buttons["书架"].waitForExistence(timeout: 10))
    }

    func launchDiscover() {
        launchAfterSplash()
        tabBars.buttons["发现"].tap()
    }
}
