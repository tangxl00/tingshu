// 听书 PC Electron 版 —— 独立窗口应用。
//
// v1.1.7：
//   a) 已下线音源（v1.1.0 接入的第三音源）整体移除——EXT_HOSTS、验证窗口与相关 IPC 随源删除，
//      通用反爬页面分类/状态机保留在 antibot-common.js（供未来音源复用）；
//   b) 详情页「上信息下章节」重排版 + 迷你播放器星标收藏（见 web/index.html）。
//
// 壳层职责：启动本地代理服务（server.js）→ 打开独立窗口加载 http://127.0.0.1:<port>/ →
// 托盘驻留（v1.0.6）。

'use strict';

const { app, BrowserWindow, Menu, Tray, nativeImage, ipcMain } = require('electron');
const { startServer } = require('./server.js');
const fs = require('fs');
const path = require('path');

// ===================== v1.1.4 P0-fix：主进程未捕获异常兜底 =====================
// 用户验收 v1.1.3 问题1：播放《凡人修仙传》第64集时弹系统弹窗
//   A JavaScript error occurred in the main process
//   Uncaught Exception: Error [ERR_HTTP_HEADERS_SENT]: Cannot write headers after they are sent to the client
//     at ServerResponse.writeHead (node:_http_server:344:11)
//     at ClientRequest.<anonymous> (打包后 main.js:13)
//     ... HTTPParser.parserOnHeadersComplete → TLSSocket.socketOnData
//
// 根因在 server.js 的上游转发链（已在那里做写头守卫 + 单条重试链的根因修复）；
// 这里是第二层兜底，保证以后任何未预料的异常都不会再以「系统弹窗」形式打断用户：
// Electron 内置的 uncaughtException 监听器（lib/browser/init.ts）逻辑是
//     process.listenerCount("uncaughtException") > 1 || dialog.showErrorBox(...)
// 只要我们自己再注册一个监听器（计数变为 2），Electron 就不再弹对话框。
// 因此这里：只写 userData/error.log，不调用 dialog.showErrorBox。

const MAX_ERROR_LOG_BYTES = 2 * 1024 * 1024;

function errorLogPath() {
  try {
    return path.join(app.getPath('userData'), 'error.log');
  } catch (e) {
    try { return path.join(app.getPath('logs'), 'error.log'); } catch (e2) { return path.join(process.cwd(), 'error.log'); }
  }
}

// 未捕获异常只落盘不弹窗；日志过大时先清空再写，避免无限膨胀
function logMainError(kind, err) {
  const msg = err && err.stack ? err.stack : (err && err.message ? err.message : String(err));
  const line = '[' + new Date().toISOString() + '] [' + kind + '] ' + msg + '\n';
  const p = errorLogPath();
  try {
    const st = fs.statSync(p);
    if (st.size > MAX_ERROR_LOG_BYTES) fs.writeFileSync(p, '', 'utf8');
  } catch (e) { /* 文件不存在或读不到，忽略 */ }
  try {
    fs.appendFileSync(p, line, 'utf8');
  } catch (e) {
    console.error('[main] 写 error.log 失败: ' + (e && e.message));
  }
  console.error('[main] ' + kind + ': ' + msg);
}

// 注册后 Electron 不再弹「A JavaScript error occurred in the main process」
process.on('uncaughtException', (err) => {
  logMainError('uncaughtException', err);
});
process.on('unhandledRejection', (reason) => {
  logMainError('unhandledRejection', reason);
});

// v1.1.1 应用图标路径
const APP_ICON_PATH = path.join(__dirname, 'app-icon.png');
function getAppIcon(){
  try {
    if (fs.existsSync(APP_ICON_PATH)) {
      const img = nativeImage.createFromPath(APP_ICON_PATH);
      if (!img.isEmpty()) return img;
    }
  } catch (e) {}
  return null;
}

let mainWindow = null;
let playWindow = null;
let serverHandle = null;
let tray = null;
let trayOk = false;
let isQuitting = false;
let playHiddenWithMain = false;

// v1.1.1：托盘动态状态
let trayPlaying = false;
let trayBook = '';
let trayChapter = '';


// v1.0.6：托盘图标内嵌 base64（32×32 PNG，应用主题色 #4f8cff 圆角底 + 播放符）
const TRAY_ICON_B64 =
  'iVBORw0KGgoAAAANSUhEUgAAACAAAAAgCAYAAABzenr0AAAEkUlEQVR4nM2XT2xUVRTGf+e+NzPMMP2HBUyMQNSFpME2xgUJGAOGxAQtiQsTg2tIiG5A3KCBmLgRxI0hoSsTdSGRTWONCZF1d7QiC+OfAJoIii2V6bQzb949Ls57djozb6YJJHiT19e5757vfPe75557roAKAIiOn9FxF/Amyk5VyijJt/tsgopQQZj2MZ9Mvi2TqV85eVIdwGwf51yewwBxBOgDcd1MgiBn//o650fvcSTphvEP9XxpiEPVu8QIIuAesHsAFDyKlgYJqvNMTL4jh2X8tO7PFfi6UScCwpRUj8mArAzU5M8aRVOgEebJRTVeDkU4qqCqOJHuzp2Y40YMjQbE3voDB2FgDwq+OxNRxSmoCEdDYGccISIEmRbJbKt1czq0HjYPw2DJvt+twu0FmF80MqW8TVMziIgQxBEAO0OEUjftnEDDw3IEzzwOL43C6FYY7jNiJI7u3IPZG/DtLHz/G6zLQei6qKGAUJIDZ7J4gnNQi2xGh16EfTtaMHRFoeZ26SpMfGeKFXLgfZcJdpt5LYINZTh90Jx7hShe7bhZBe/tvW+H2WwoG4brElkdCUgiezEPH7wG2zbabyeQSyKlVVoRUyy13bbRbIt5+92qUlcCTmCpDkf2wZZhm3Xo4Nc/4fK1xJlYQHZawNCZ0y3DhrFUz1ahjYATWKxZoO0dMSdBYvxPFU59Bacuws+3LOJFOq9x6Mx274hhLdY6k2gjIAJxDPvHmjsT0AD6ijD9Exz73AJtoWrSQ3bE7x8zzE7L0EYgimGoDGNbVxRJWxpo5XUG9uU0vPUpTF0x507snS5Laju21TCjuAcBSbLco4NmkPa1tlTywRLMLcLH38Cxz+DKdXOa2qTvobJhNjqosJoAtm4DSYbrkVKJve2KgRL8+Ae8ewHevwjX/zIVtCktD5RsfOt87v/US+V2NsO/K1BrrN08bMUKnAUWdE8gJGOj2HbHk5vg4G54YfvqMSnEQtXGt4q6moBapN+6C/MVW7tO+9yJ9S9U4ZEyHNwFB56z/N+cJVXtPV8xzDBoxwtbwXOBGczcgD0jtob/BRUmdaVm+/yVZ+H1XbCp376nOyFtXi2HzNwwzP7SyhGeSUAVggCmZoyAdZr3hod7S/D80/DGbtj+mH2OvRHLWrKpGcPsmDVbO7zC+oIdrZevWSaLYovW/hK89+rKqeiTHB90COWGN5UuXzOs/mL77DsSSEkU83DuEjy12XJ6w8MTm+xJiw2XsYdS5zfvGEYxn72lO0KoGsBSHU5csH2dFhdRDGi73M3HcejM5sQFwwhddnWUmQe8WjExV4HjX1iRkR7HzTVAc9Snx/Glq2YzV0kKki4JTQ58pPpQSjIAgRCl2q0u9GpBVi7AD7/D7M2kKB3ILkrLBYuTXs5RqiEwHeTY06jhsypjTWr+Ut4MlyP45XZ7Wd5XZC1lOarEYR4X15l2qpwVEBE8Pe4WPgm0QGxt1xfsKeSsz/vezrH7gBe7H5x1k8dlKlpmojhATtV89ERg5aRLz/+13IoUvCq+OEAuWmZi8rhM/R8upw/3ev4v0foc8pPxAOAAAAAASUVORK5CYII=';

async function bootstrap() {
  // v1.1.13 M1：传 userData，同步凭据（token）落盘到 userData/sync-store.json
  serverHandle = await startServer(null, { userData: require('electron').app.getPath('userData') });
  const addr = 'http://127.0.0.1:' + serverHandle.port;

  Menu.setApplicationMenu(null);
  const appIcon = getAppIcon();
  mainWindow = new BrowserWindow({
    width: 1200,
    height: 800,
    minWidth: 480,
    minHeight: 600,
    title: '听书PC',
    backgroundColor: '#111418',
    autoHideMenuBar: true,
    show: false,
    icon: appIcon || undefined,
    webPreferences: {
      preload: path.join(__dirname, 'web', 'preload.js'),
      contextIsolation: true,
      nodeIntegration: false,
      sandbox: true,
    },
  });

  // 外链域名白名单（仅保留在线音源域）
  const EXT_HOSTS = [
    /^([a-z0-9-]+\.)*tingyou\.fm$/i,
    /^([a-z0-9-]+\.)*hgeuz\.cn$/i,
  ];
  function isAllowedExternal(u) {
    try { const p = new URL(u); return p.protocol === 'https:' && EXT_HOSTS.some(re => re.test(p.hostname)); }
    catch (_) { return false; }
  }

  function attachGuards(win) {
    win.webContents.setWindowOpenHandler(({ url }) => {
      if (isAllowedExternal(url)) {
        require('electron').shell.openExternal(url);
      }
      return { action: 'deny' };
    });
    win.webContents.on('will-navigate', (e, url) => {
      try { if (new URL(url).origin !== new URL(addr).origin) e.preventDefault(); }
      catch (_) { e.preventDefault(); }
    });
  }
  attachGuards(mainWindow);

  // v1.0.4：主窗口 window.open('/player.html') → 由主进程创建/聚焦独立播放窗口
  mainWindow.webContents.setWindowOpenHandler(({ url }) => {
    try {
      const u = new URL(url);
      if (u.origin === new URL(addr).origin && u.pathname === '/player.html') {
        if (playWindow && !playWindow.isDestroyed()) {
          if (!playWindow.isVisible()) playWindow.show();
          playWindow.focus();
        } else {
          playWindow = new BrowserWindow({
            width: 1000, height: 700, minWidth: 480, minHeight: 480,
            title: '听书·播放', backgroundColor: '#111418', autoHideMenuBar: true,
            parent: mainWindow, show: true,
            webPreferences: { preload: path.join(__dirname, 'web', 'preload.js'), contextIsolation: true, nodeIntegration: false, sandbox: true },
          });
          attachGuards(playWindow);
          playWindow.on('closed', () => { playWindow = null; });
          playWindow.loadURL(new URL('/player.html', addr).href).catch(() => {});
        }
        return { action: 'deny' };
      }
    } catch (_) { }
    if (isAllowedExternal(url)) {
      require('electron').shell.openExternal(url);
    }
    return { action: 'deny' };
  });

  mainWindow.once('ready-to-show', () => mainWindow.show());

  mainWindow.on('close', (e) => {
    if (trayOk && !isQuitting) {
      e.preventDefault();
      hideToTray();
    }
  });
  mainWindow.on('closed', () => {
    mainWindow = null;
    if (playWindow && !playWindow.isDestroyed()) playWindow.destroy();
  });

  setupTray(addr);

  mainWindow.webContents.on('console-message', (_e, _level, message) => {
    console.log('[renderer] ' + message);
  });
  mainWindow.webContents.on('did-fail-load', (_e, code, desc, url) => {
    console.log('[app] 加载失败: ' + code + ' ' + desc + ' ' + url);
  });

  // v1.1.1：IPC——渲染进程上报托盘状态（播放中/暂停、书名、章节名）
  ipcMain.on('tray:state', (_event, state) => {
    trayPlaying = !!(state && state.playing);
    trayBook = (state && state.book) || '';
    trayChapter = (state && state.chapter) || '';
    updateTray();
  });

  await mainWindow.loadURL(addr);
  console.log('[app] 窗口已加载界面: ' + addr);
}

// （v1.1.7：原第三音源的反爬验证窗口整段已随源移除；antibot-common.js 保留为通用模块）

function setupTray(addr) {
  try {
    // v1.1.1：优先使用 APP_ICON_PATH，fallback 到内嵌 base64
    let icon = getAppIcon();
    if (!icon || icon.isEmpty()) {
      icon = nativeImage.createFromDataURL('data:image/png;base64,' + TRAY_ICON_B64);
    }
    if (icon.isEmpty()) throw new Error('icon decode failed');
    tray = new Tray(icon);
    tray.setToolTip('听书');
    rebuildTrayMenu();
    tray.on('click', () => restoreFromTray());
    tray.on('double-click', () => restoreFromTray());
    trayOk = true;
    console.log('[app] 托盘已创建');
  } catch (err) {
    trayOk = false;
    console.log('[app] 系统托盘不可用（' + (err && err.message ? err.message : String(err)) + '）');
  }
}

// v1.1.1：根据当前播放状态重建托盘菜单 + tooltip
function updateTray() {
  if (!tray || tray.isDestroyed()) return;
  if (trayBook) {
    tray.setToolTip('《' + trayBook + '》 - ' + trayChapter);
  } else {
    tray.setToolTip('听书');
  }
  rebuildTrayMenu();
}

function rebuildTrayMenu() {
  if (!tray) return;
  const headlessTest = process.argv.some(function (a) { return a.indexOf('ozone-platform=headless') !== -1; });
  if (headlessTest) {
    console.log('[app] headless 测试环境：跳过 setContextMenu');
    return;
  }
  const template = [
    {
      label: trayPlaying ? '暂停' : '播放',
      click: () => {
        if (mainWindow && !mainWindow.isDestroyed()) {
          mainWindow.webContents.send('tray:cmd', 'toggle');
        }
      },
    },
    { type: 'separator' },
    {
      label: '上一章',
      click: () => {
        if (mainWindow && !mainWindow.isDestroyed()) {
          mainWindow.webContents.send('tray:cmd', 'prev');
        }
      },
    },
    {
      label: '下一章',
      click: () => {
        if (mainWindow && !mainWindow.isDestroyed()) {
          mainWindow.webContents.send('tray:cmd', 'next');
        }
      },
    },
    { type: 'separator' },
    {
      label: '显示主窗口',
      click: () => restoreFromTray(),
    },
    { type: 'separator' },
    {
      label: '退出',
      click: () => {
        isQuitting = true;
        app.quit();
      },
    },
  ];
  tray.setContextMenu(Menu.buildFromTemplate(template));
}

function hideToTray() {
  playHiddenWithMain = !!(playWindow && !playWindow.isDestroyed() && playWindow.isVisible());
  if (playHiddenWithMain) playWindow.hide();
  mainWindow.hide();
  console.log('[app] 主窗口已最小化到托盘');
}

function restoreFromTray() {
  if (!mainWindow || mainWindow.isDestroyed()) return;
  mainWindow.show();
  mainWindow.focus();
  if (playHiddenWithMain && playWindow && !playWindow.isDestroyed()) {
    playWindow.show();
  }
  playHiddenWithMain = false;
}

if (process.argv.some(function (a) { return a.indexOf('ozone-platform=headless') !== -1; })) {
  global.__t105Test = {
    closeMain: function () { if (mainWindow && !mainWindow.isDestroyed()) mainWindow.close(); },
    state: function () {
      return {
        trayOk: trayOk,
        isQuitting: isQuitting,
        mainHidden: !!(mainWindow && !mainWindow.isDestroyed() && !mainWindow.isVisible()),
        playHidden: !!(playWindow && !playWindow.isDestroyed() && !playWindow.isVisible()),
      };
    },
  };
  console.log('[app] 无头测试钩子已激活');
}

app.on('before-quit', () => { isQuitting = true; });
app.on('will-quit', () => {
  if (tray) { try { tray.destroy(); } catch (_) { } tray = null; }
});

app.on('window-all-closed', () => {
  if (serverHandle && serverHandle.server) {
    try { serverHandle.server.close(); } catch (_) { }
  }
  app.quit();
});

app.whenReady().then(bootstrap).catch((err) => {
  console.error('启动失败：', err);
  app.quit();
});
