import 'package:flutter/material.dart' hide MenuItem;
import 'package:tray_manager/tray_manager.dart';
import 'package:window_manager/window_manager.dart';

/// Windows 托盘服务：关闭窗口 → 隐藏到系统托盘（后台继续播放），
/// 双击托盘图标恢复窗口，右键菜单「显示窗口 / 退出」。
/// 仅 Windows 使用；移动端 bootstrap 不调用本服务。
class DesktopTrayService {
  DesktopTrayService._();

  static final DesktopTrayService instance = DesktopTrayService._();

  bool _initialized = false;

  /// 在 bootstrap 内、runApp 前调用（仅 Windows）。
  Future<void> init() async {
    if (_initialized) return;
    _initialized = true;

    await WindowManager.instance.ensureInitialized();

    // 关闭按钮拦截：不退出，隐藏到托盘。
    await WindowManager.instance.setPreventClose(true);
    WindowManager.instance.addListener(_WindowCloseInterceptor());

    // 托盘图标：tray_manager 0.3.2 的 setIcon 会拼到 data/flutter_assets 下，
    // 因此传 pubspec 已声明的 asset 名（Windows 支持 png）。
    await TrayManager.instance.setIcon('assets/logo.png');
    await TrayManager.instance.setToolTip('听书');

    await TrayManager.instance.setContextMenu(
      Menu(
        items: [
          MenuItem(key: 'show_window', label: '显示窗口'),
          MenuItem.separator(),
          MenuItem(key: 'exit_app', label: '退出'),
        ],
      ),
    );
    TrayManager.instance.addListener(_TrayEventHandler());
  }

  Future<void> showWindow() async {
    await WindowManager.instance.show();
    await WindowManager.instance.focus();
  }

  /// 真正退出：先解除 preventClose，再 destroy（绕过 veto）。
  Future<void> exitApp() async {
    await TrayManager.instance.destroy();
    await WindowManager.instance.setPreventClose(false);
    await WindowManager.instance.destroy();
  }
}

/// 拦截窗口关闭请求 → 隐藏到托盘，不结束进程。
class _WindowCloseInterceptor extends WindowListener {
  @override
  void onWindowClose() async {
    final isPreventing = await WindowManager.instance.isPreventClose();
    if (!isPreventing) return;
    await WindowManager.instance.hide();
  }
}

/// 托盘事件：左键双击恢复窗口；右键弹出菜单；菜单项显示/退出。
class _TrayEventHandler extends TrayListener {
  @override
  void onTrayIconMouseDown() {
    // 左键单击即恢复，符合「点托盘图标回到窗口」直觉。
    DesktopTrayService.instance.showWindow();
  }

  @override
  void onTrayIconRightMouseDown() {
    TrayManager.instance.popUpContextMenu();
  }

  @override
  void onTrayMenuItemClick(MenuItem menuItem) {
    if (menuItem.key == 'show_window') {
      DesktopTrayService.instance.showWindow();
    } else if (menuItem.key == 'exit_app') {
      DesktopTrayService.instance.exitApp();
    }
  }
}
