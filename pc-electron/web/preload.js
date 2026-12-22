// v1.1.8 preload — 以最小代价把 IPC 桥暴露给渲染进程（保持 contextIsolation 与 sandbox）。
// （v1.1.7：原第三音源的反爬验证触发桥已随源移除。）
const { contextBridge, ipcRenderer } = require('electron');

// v1.1.1：托盘状态上报 + 指令监听桥
contextBridge.exposeInMainWorld('tray', {
  reportState: (state) => ipcRenderer.send('tray:state', state),
  onCmd: (callback) => ipcRenderer.on('tray:cmd', (_event, cmd) => callback(cmd)),
});

// 轻量版本信息桥 — 给「关于」页和测试断言用
contextBridge.exposeInMainWorld('appInfo', {
  version: '1.1.14',
  electron: process.versions.electron || null,
  chrome: process.versions.chrome || null,
  node: process.versions.node || null,
});
