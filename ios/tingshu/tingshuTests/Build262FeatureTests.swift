import XCTest
@testable import tingshu

/// v2.6.2：图标勾选状态不回退 + 列表行按钮整行热区守卫。
/// 不锁版本号、不锁 README。
final class Build262FeatureTests: XCTestCase {

    private static func source(_ rel: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // tingshuTests
            .deletingLastPathComponent()   // tingshu (project dir)
        return try String(contentsOf: root.appendingPathComponent(rel), encoding: .utf8)
    }

    /// 冷启动读不到系统图标名时，勾选状态须保留 UserDefaults 持久化值，不得回退经典。
    func testIconRestoreKeepsPersistedModeWhenSystemNameUnavailable() throws {
        let store = try Self.source("tingshu/Data/AppIconStore.swift")
        XCTAssertTrue(store.contains("guard let name = UIApplication.shared.alternateIconName else { return }"),
                      "系统图标名读不到时必须直接返回，保留持久化勾选状态")
        XCTAssertFalse(store.contains("} ?? 0"),
                       "匹配不到系统图标名时不得 ?? 0 回退经典")
        XCTAssertTrue(store.contains("if let systemMode, systemMode != iconMode"),
                      "只有明确匹配到某款图标时才校正勾选状态")
        // 兼容存量短名
        XCTAssertTrue(store.contains("dropFirst(\"Alternate\".count)"),
                      "restore 仍须兼容存量短名图标")
    }

    /// 含 Spacer 的列表行 Button 必须有整行热区，否则只有文字/图标可点。
    func testListRowButtonsHaveFullRowHitArea() throws {
        let mine = try Self.source("tingshu/UI/Mine/MineScreen.swift")
        // 检查更新 + 清理缓存两行：在按钮标签块内加 contentShape(Rectangle())
        let updateAnchor = "Task { await checkUpdate() }"
        let updateBlock = Self.buttonBlock(containing: updateAnchor, in: mine)
        XCTAssertTrue(updateBlock.contains(".contentShape(Rectangle())"),
                      "检查更新行整行可点（含 Spacer 空白）")
        let cacheAnchor = "showClearCacheConfirm = true"
        let cacheBlock = Self.buttonBlock(containing: cacheAnchor, in: mine)
        XCTAssertTrue(cacheBlock.contains(".contentShape(Rectangle())"),
                      "清理缓存行整行可点（含 Spacer 空白）")

        let album = try Self.source("tingshu/UI/Album/AlbumScreen.swift")
        let chapterAnchor = "startPlayback(ch)"
        let chapterBlock = Self.buttonBlock(containing: chapterAnchor, in: album)
        XCTAssertTrue(chapterBlock.contains(".contentShape(Rectangle())"),
                      "章节行整行可点（含 Spacer 空白）")
    }

    /// 取包含 anchor 的 Button 块（到 .buttonStyle 或块闭合为止）。
    private static func buttonBlock(containing anchor: String, in text: String) -> String {
        let lines = text.split(separator: "\n").map(String.init)
        guard let i = lines.firstIndex(where: { $0.contains(anchor) }) else { return "" }
        var start = i
        while start > 0 && !lines[start].contains("Button {") { start -= 1 }
        var seg: [String] = []
        for j in start..<min(start + 45, lines.count) {
            seg.append(lines[j])
            if j > i && (lines[j].contains(".buttonStyle") || lines[j].contains(".disabled(")) { break }
        }
        return seg.joined(separator: "\n")
    }
}
