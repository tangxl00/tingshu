import XCTest
@testable import tingshu

/// v2.5.0 守卫：发现页四色胶囊导航（音源蓝 / 分段青紫橙，整组居中，
/// 字号同搜索提示，间距 10pt，文字与箭头 6pt），双端同步。
final class Build250FeatureTests: XCTestCase {
    private static func source(_ rel: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(rel), encoding: .utf8)
    }

    func testFourColorCapsuleNavigationBothPlatforms() throws {
        let ios = try Self.source("tingshu/UI/Discover/DiscoverScreen.swift")
        XCTAssertTrue(ios.contains("private static let capsuleColors: [Color] = [.teal, .purple, .orange, .blue]"))
        XCTAssertTrue(ios.contains("HStack(spacing: 10)"))
        XCTAssertTrue(ios.contains(".frame(maxWidth: .infinity, alignment: .center)"))
        XCTAssertTrue(ios.contains("HStack(spacing: 6)"))
        XCTAssertTrue(ios.contains(".font(.body)"))
        XCTAssertTrue(ios.contains(".font(.footnote)"))
        XCTAssertTrue(ios.contains(".padding(.horizontal, 10)"))
        XCTAssertTrue(ios.contains(".padding(.vertical, 6)"))
        XCTAssertTrue(ios.contains(".background(Color.blue.opacity(0.12))"))
        XCTAssertTrue(ios.contains(".foregroundStyle(Color.blue)"))
        XCTAssertTrue(ios.contains(".background(capsuleColor(at: index).opacity(0.12))"))
        XCTAssertTrue(ios.contains(".foregroundStyle(capsuleColor(at: index))"))
        XCTAssertTrue(ios.contains("ForEach(Array(groups.enumerated()), id: \\.element.id)"))
        let navBlock = (ios.components(separatedBy: "v2.5.0 · 四色胶囊标签").last ?? "")
            .components(separatedBy: "if let error = viewModel.loadError").first ?? ""
        XCTAssertFalse(navBlock.contains("HStack(spacing: 8) {"))

        let and = try Self.source("../../android_app/lib/ios_style/discover_screen.dart")
        XCTAssertTrue(and.contains("static const List<Color> _capsuleColors = <Color>["))
        XCTAssertTrue(and.contains("Colors.teal"))
        XCTAssertTrue(and.contains("Colors.deepPurple"))
        XCTAssertTrue(and.contains("Colors.amber"))
        XCTAssertTrue(and.contains("Colors.blue"))
        XCTAssertTrue(and.contains("mainAxisAlignment: MainAxisAlignment.center"))
        XCTAssertTrue(and.contains("_capsuleChild("))
        XCTAssertTrue(and.contains("fontSize: 16"))
        XCTAssertTrue(and.contains("const SizedBox(width: 10)"))
        XCTAssertTrue(and.contains("borderRadius: BorderRadius.circular(8)"))
        XCTAssertTrue(and.contains("Icons.expand_more"))
        XCTAssertTrue(and.contains("groups.asMap().entries.expand((entry) {"))
        let nav = try XCTUnwrap(and.components(separatedBy: "groups.asMap().entries.expand((entry) {").first)
        XCTAssertFalse(nav.contains("SingleChildScrollView("))
    }

    func testVersionLanding250() throws {
        let yml = try Self.source("../../ios/tingshu/project.yml")
        XCTAssertTrue(yml.contains("MARKETING_VERSION: 2.7.3"))
        XCTAssertTrue(yml.contains("CURRENT_PROJECT_VERSION: 136"))
        let plist = try Self.source("../../ios/tingshu/tingshu/Info.plist")
        XCTAssertTrue(plist.contains("<string>2.7.3</string>"))
        XCTAssertTrue(plist.contains("<string>136</string>"))
        let pubspec = try Self.source("../../android_app/pubspec.yaml")
        XCTAssertTrue(pubspec.contains("version: 2.7.3+85"))
        let meta = try Self.source("../../android_app/lib/core/app_meta.dart")
        XCTAssertTrue(meta.contains("version = '2.7.3'"))
    }
}
