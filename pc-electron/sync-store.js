'use strict';
// ============================================================================
// sync-store.js — 同步凭据的服务端（主进程侧）持久化
//
// 按技术方案：token 不进渲染进程（XSS 面）。access/refresh token、user、device_id
// 由 server.js 侧持有并落盘（Electron 环境为 userData/sync-store.json）。
// 渲染进程只通过本地 /cloud/* 代理端点交互，永远接触不到 token。
// 无 filePath（测试环境）时为纯内存态。
// ============================================================================

const fs = require('fs');
const path = require('path');

function createStore(filePath) {
  let data = { access_token: null, access_expire_at: 0, refresh_token: null, refresh_expire_at: 0, user: null, device_id: null };
  function load() {
    if (!filePath) return;
    try { const j = JSON.parse(fs.readFileSync(filePath, 'utf8')); if (j && typeof j === 'object') data = Object.assign(data, j); }
    catch (e) { /* 首次运行或文件损坏，从空态开始 */ }
  }
  function save() {
    if (!filePath) return;
    try {
      fs.mkdirSync(path.dirname(filePath), { recursive: true });
      fs.writeFileSync(filePath, JSON.stringify(data, null, 1), 'utf8');
    } catch (e) { console.warn('[sync-store] 落盘失败: ' + (e && e.message)); }
  }
  load();
  return {
    get() { return JSON.parse(JSON.stringify(data)); },
    hasAccount() { return !!(data.user && data.user.user_id && data.refresh_token); },
    setTokens(t) {
      data.access_token = t.access_token || null;
      data.access_expire_at = t.access_expire_at || 0;
      if (t.refresh_token) { data.refresh_token = t.refresh_token; data.refresh_expire_at = t.refresh_expire_at || 0; }
      if (t.user) data.user = t.user;
      if (t.device_id) data.device_id = t.device_id;
      save();
    },
    clear() { data = { access_token: null, access_expire_at: 0, refresh_token: null, refresh_expire_at: 0, user: null, device_id: null }; save(); },
    filePath: filePath || null,
  };
}

module.exports = { createStore };
