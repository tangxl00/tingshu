import XCTest
import UIKit
@testable import tingshu

/// 全局收键盘策略单测（CI 稳定性优化）：把「点击命中视图是否触发收键盘」的判定
/// 从 XCUITest 手势用例下沉到纯函数，毫秒级、不依赖模拟器/网络/时序。
/// 原 UI 用例 testG_multiPointTap... 缩为 smoke，仅验证 recognizer 安装后的端到端连通。
final class KeyboardDismissPolicyTests: XCTestCase {

    func testNilHitViewDismisses() {
        XCTAssertTrue(KeyboardDismissPolicy.shouldDismissKeyboard(from: nil))
    }

    func testPlainViewDismisses() {
        let root = UIView()
        XCTAssertTrue(KeyboardDismissPolicy.shouldDismissKeyboard(from: root))
    }

    func testTextFieldHitDoesNotDismiss() {
        let field = UITextField()
        XCTAssertFalse(KeyboardDismissPolicy.shouldDismissKeyboard(from: field))
    }

    func testTextViewHitDoesNotDismiss() {
        let view = UITextView()
        XCTAssertFalse(KeyboardDismissPolicy.shouldDismissKeyboard(from: view))
    }

    /// 命中视图未必是输入框本身（子视图叠加场景），向上遍历父链必须仍命中输入框。
    func testDescendantOfTextFieldDoesNotDismiss() {
        let field = UITextField()
        let overlay = UIView()
        field.addSubview(overlay)
        XCTAssertFalse(KeyboardDismissPolicy.shouldDismissKeyboard(from: overlay))
    }

    func testSiblingTextFieldDoesNotAffectPlainView() {
        let root = UIView()
        let field = UITextField()
        root.addSubview(field)
        let unrelated = UIView()
        root.addSubview(unrelated)
        XCTAssertTrue(KeyboardDismissPolicy.shouldDismissKeyboard(from: unrelated))
    }
}
