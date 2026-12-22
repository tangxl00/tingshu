# 听书 PC · Electron 版（v1.1.14）

Windows x64 听书桌面端，独立单文件便携 exe。源码来自 `听书PC-Electron-v1.1.14-源码.zip`。

## 架构

- `main.js` — Electron 主进程：窗口、托盘（含播放/暂停/上下章/退出）、IPC
- `server.js` — 本地 Node HTTP 服务（端口 19860，占用自动 +1）；音源代理：听友FM `/api/*`、B站 `/bili/*`、易听书 `/msrc/*`；云同步 `/cloud/*`；诊断 `/diag`
- `proxy-common.js` — 系统代理探测（环境变量 / Windows 注册表 / PAC）与 CONNECT 隧道
- `sync-cloud.js` / `sync-store.js` — 账号与云同步（邮箱验证码、token、增量同步）
- `antibot-common.js` — 反爬验证页面通用状态机
- `web/` — 前端 UI（index.html 主界面 / player.html 独立播放窗 / preload.js）

## 本地运行

```bash
npm install
npm start
```

仅启动后端服务（脱离 Electron 冒烟测试）：

```bash
node server.js
```

## 打包单文件便携 exe

```bash
env -u ELECTRON_RUN_AS_NODE npx electron-builder --win --x64
```

产物：`dist/TingYou-PC-Electron-1.1.14-x64-PORTABLE.exe`（约 78MB，双击直接运行，解压到系统临时目录，无 7z 文件关联）。

### 关键坑

1. **`ELECTRON_RUN_AS_NODE=1`**：WorkBuddy 宿主环境会设此变量，导致 `electron.exe --version` 返回 Node 版本、打包/运行异常。所有 electron 命令前必须 `env -u ELECTRON_RUN_AS_NODE`。
2. **electron-builder 配置**：`portable` 不是独立顶层字段；`useSplashScreen` 无效，正确字段是 `splashImage`。配置见 `package.json` 的 `build` 段。
3. **GPU 崩溃**：在无图形/远程桌面环境，Chromium GPU 进程会崩溃退出。加 `--disable-gpu --disable-gpu-compositing --in-process-gpu --disable-software-rasterizer --no-sandbox` 可在无头环境跑通服务层（正常桌面双击无需这些参数）。

## 交付白名单

`test/pack-manifest.js` 定义 asar 交付白名单（13 项），`test/pack-gate.js` 校验产物无开发文件、无敏感 token、sha256 与源码一致。打包时 `package.json` 的 `build.files` 必须与之保持同源，避免 test/ 目录混入。
