'use strict';

// 听书 · 检查更新 API 代理（腾讯云 SCF / Node.js 18）
// 作用：集中一个独占出口 IP 请求 GitHub API，带 token 提额，结果缓存 10 分钟。
// App 端只访问本函数，不再直连 api.github.com，从根本上规避共享 NAT 出口的 403。
//
// v2 新增：调用量统计。计数持久化到 GitHub 仓库 stats/proxy-count.json。
// GitHub 文件是唯一真源；每次 /latest 累加增量，串行化写回，/stats 读真源。
// v3：计数写入迁到独立分支 proxy-stats，main 不再产生计数 commit，彻底与 CI 解耦。

const https = require('https');
const crypto = require('crypto');

const REPO_OWNER = 'tangxl00';
const REPO_NAME = 'tingshu';
const GITHUB_API = `https://api.github.com/repos/${REPO_OWNER}/${REPO_NAME}/releases/latest`;
const GITHUB_TOKEN = process.env.GITHUB_TOKEN || '';
const CACHE_TTL_MS = 10 * 60 * 1000;
const REQ_TIMEOUT_MS = 8000;

const STATS_PATH = 'stats/proxy-count.json';
// 计数写入独立分支：main 不再产生计数 commit，CI 不受发版窗口以外的写操作干扰。
const STATS_BRANCH = 'proxy-stats';
const STATS_FILE_API = `https://api.github.com/repos/${REPO_OWNER}/${REPO_NAME}/contents/${STATS_PATH}`;

// v2.4.1：悦听索引远程更新。索引文件托管在 proxy-stats 分支（与计数同分支、不触发 CI）。
// 换索引只推该分支文件，已安装用户冷启动每日检查即自动更新，无需发版。
// App 拉到后写本地覆盖索引；失败/缺失回退随包 ytysxs_index.txt。
const YTYSXS_INDEX_PATH = 'stats/ytysxs_index.txt';
const YTYSXS_INDEX_API = `https://api.github.com/repos/${REPO_OWNER}/${REPO_NAME}/contents/${YTYSXS_INDEX_PATH}`;

// v2.4.6：匿名使用统计（音源分布 / 播放失败 / 网络失败 / 版本分布）。
// 独立文件，与调用量计数解耦；只存聚合计数与设备摘要，无原文、无个人信息。
const USAGE_PATH = 'stats/usage-stats.json';
const USAGE_FILE_API = `https://api.github.com/repos/${REPO_OWNER}/${REPO_NAME}/contents/${USAGE_PATH}`;

// v2.2.2：音源配置下发（与仓库根 source_config.json 同构）。
// 换域时只改这份常量并重新部署云函数，已安装用户冷启动拉更新即自动切新域，无需更新 App。
// 音频直链域随 play_url 变化，必须留在 allowedHosts；本配置只放行音源域，不放行任意域。
const SOURCE_CONFIG = {
  version: 1,
  apiBase: 'https://tingyoufm.com/listening-api/',
  fallback: ['https://tingyou.fm/listening-api/'],
  headers: { 'x-listening-timezone': 'Asia/Shanghai' },
  allowedHosts: ['tingyoufm.com', 'tingyou.fm', 'tingyou8.vip', 'fdhtbz.cn'],
};

// v2.2.6：网关配置兼容字段（与双端 GatewayConfig 同构）。
// 真实签名链路（AES-256-CBC + MD5 + /bp/url2 + 302）已在双端本地实现并经样本验证，
// 网关地址/算法是协议固定的，不从云端下发。token 由用户深链/手动配置，不进云函数。
// 此字段仅保留 enabled=false 占位，供旧版解析兼容与白名单扩展，不承载实际播放。
const GATEWAY_CONFIG = {
  enabled: false,
  baseUrl: '',
  resolvePath: '',
  method: 'GET',
  authScheme: 'Bearer',
  urlKeyPath: 'url',
  query: {},
  allowHosts: [],
};

let cache = { data: null, ts: 0 };

// 计数状态：pendingDelta 是尚未写回 GitHub 的增量，writeQueue 串行化写入。
let pendingDelta = 0;
let pendingDays = {};        // { 'YYYY-MM-DD': n } 尚未写回的按日增量
// v2.4.4：匿名设备去重。只存 SHA-256 摘要（前 16 位 hex），无原始 UUID。
let pendingDevices = {};     // { 'YYYY-MM-DD': Set<hash> } 当日上报设备摘要
let pendingKnown = new Set();  // 累计设备摘要（去重后写回 knownDevices）
let writeQueue = Promise.resolve();
let lastStatsError = null;
let lastWriteAt = 0;

// v2.4.6：usage 增量 { sourcePlays, playFailures, networkFailures, versions }
let pendingUsage = { days: {}, versions: {} };
let usageQueue = Promise.resolve();
let lastUsageError = null;

function todayCN() {
  return new Date(Date.now() + 8 * 3600 * 1000).toISOString().slice(0, 10);
}


// ---------- v2.4.6 匿名使用统计 ----------
function defaultUsage() {
  return { days: {}, versions: {}, startedAt: new Date().toISOString(), sha: null };
}

async function loadUsage() {
  try {
    const file = await githubRequest('GET', USAGE_FILE_API + '?ref=' + STATS_BRANCH);
    const content = JSON.parse(Buffer.from(file.content || '', 'base64').toString('utf8'));
    return {
      days: (content.days && typeof content.days === 'object') ? content.days : {},
      versions: (content.versions && typeof content.versions === 'object') ? content.versions : {},
      startedAt: content.startedAt || new Date().toISOString(),
      sha: file.sha
    };
  } catch (e) {
    if (e.status === 404) return defaultUsage();
    throw e;
  }
}

async function saveUsage(snapshot) {
  let sha = snapshot.sha;
  try {
    const cur = await githubRequest('GET', USAGE_FILE_API + '?ref=' + STATS_BRANCH);
    sha = cur.sha;
  } catch (e) {
    if (e.status !== 404) throw e;
    sha = null;
  }
  const payload = {
    message: 'chore: update anonymous usage stats',
    branch: STATS_BRANCH,
    content: Buffer.from(JSON.stringify({
      days: snapshot.days,
      versions: snapshot.versions,
      startedAt: snapshot.startedAt,
      updatedAt: new Date().toISOString()
    }, null, 2)).toString('base64')
  };
  if (sha) payload.sha = sha;
  return githubRequest('PUT', USAGE_FILE_API, payload);
}

function bump(obj, key, n) {
  const k = String(key || 'unknown').slice(0, 32);
  obj[k] = (Number(obj[k]) || 0) + (Number(n) || 0);
}

// 接收客户端 POST /usage 的增量；版本从 User-Agent 提取，原始 UUID 仅取摘要（不入文件）。
function recordUsage(body, rawDeviceId, userAgent) {
  try {
    const day = todayCN();
    if (!pendingUsage.days[day]) {
      pendingUsage.days[day] = { sourcePlays: {}, playFailures: {}, networkFailures: 0, networkFailureSources: {}, networkFailureReasons: {}, devices: [] };
    }
    const d = pendingUsage.days[day];
    const b = body && typeof body === 'object' ? body : {};
    for (const [k, v] of Object.entries(b.sourcePlays || {})) bump(d.sourcePlays, k, v);
    for (const [k, v] of Object.entries(b.playFailures || {})) bump(d.playFailures, k, v);
    d.networkFailures += Number(b.networkFailures) || 0;
    for (const [k, v] of Object.entries(b.networkFailureSources || {})) bump(d.networkFailureSources, k, v);
    for (const [k, v] of Object.entries(b.networkFailureReasons || {})) bump(d.networkFailureReasons, k, v);

    // 设备摘要（仅 16 位 hex，无原文），用于按日去重与累计。
    const h = hashDevice(rawDeviceId);
    if (h && !d.devices.includes(h)) d.devices.push(h);

    // 版本分布：从 UA 形如 TingYou/2.4.6 提取。
    const m = String(userAgent || '').match(/TingYou\/([0-9.]+)/);
    if (m) bump(pendingUsage.versions, m[1], 1);

    flushUsage();
  } catch (e) {
    lastUsageError = String(e.message || e).slice(0, 200);
  }
}

function flushUsage() {
  usageQueue = usageQueue.then(async () => {
    const take = pendingUsage;
    if (Object.keys(take.days).length === 0 && Object.keys(take.versions).length === 0) return;
    pendingUsage = { days: {}, versions: {} };
    try {
      const base = await loadUsage();
      const days = Object.assign({}, base.days);
      for (const day of Object.keys(take.days)) {
        const inc = take.days[day];
        const cur = days[day] || { sourcePlays: {}, playFailures: {}, networkFailures: 0, networkFailureSources: {}, networkFailureReasons: {}, devices: [] };
        for (const [k, v] of Object.entries(inc.sourcePlays || {})) bump(cur.sourcePlays, k, v);
        for (const [k, v] of Object.entries(inc.playFailures || {})) bump(cur.playFailures, k, v);
        cur.networkFailures = (Number(cur.networkFailures) || 0) + (Number(inc.networkFailures) || 0);
        if (!cur.networkFailureSources) cur.networkFailureSources = {};
        if (!cur.networkFailureReasons) cur.networkFailureReasons = {};
        for (const [k, v] of Object.entries(inc.networkFailureSources || {})) bump(cur.networkFailureSources, k, v);
        for (const [k, v] of Object.entries(inc.networkFailureReasons || {})) bump(cur.networkFailureReasons, k, v);
        const set = new Set(Array.isArray(cur.devices) ? cur.devices : []);
        for (const h of inc.devices || []) set.add(h);
        cur.devices = Array.from(set);
        days[day] = cur;
      }
      const versions = Object.assign({}, base.versions);
      for (const [k, v] of Object.entries(take.versions || {})) bump(versions, k, v);
      await saveUsage({ days, versions, startedAt: base.startedAt });
      lastUsageError = null;
    } catch (e) {
      // 写失败：把增量并回 pending，下次再试。
      for (const day of Object.keys(take.days)) {
        const inc = take.days[day];
        const cur = pendingUsage.days[day] || (pendingUsage.days[day] = { sourcePlays: {}, playFailures: {}, networkFailures: 0, networkFailureSources: {}, networkFailureReasons: {}, devices: [] });
        for (const [k, v] of Object.entries(inc.sourcePlays || {})) bump(cur.sourcePlays, k, v);
        for (const [k, v] of Object.entries(inc.playFailures || {})) bump(cur.playFailures, k, v);
        cur.networkFailures += inc.networkFailures || 0;
        if (!cur.networkFailureSources) cur.networkFailureSources = {};
        if (!cur.networkFailureReasons) cur.networkFailureReasons = {};
        for (const [k, v] of Object.entries(inc.networkFailureSources || {})) bump(cur.networkFailureSources, k, v);
        for (const [k, v] of Object.entries(inc.networkFailureReasons || {})) bump(cur.networkFailureReasons, k, v);
        for (const h of inc.devices || []) if (!cur.devices.includes(h)) cur.devices.push(h);
      }
      for (const [k, v] of Object.entries(take.versions || {})) bump(pendingUsage.versions, k, v);
      lastUsageError = String(e.message || e).slice(0, 200);
    }
  }).catch(() => {});
  return usageQueue;
}

async function handleUsage(event) {
  const body = typeof event.body === 'string' ? JSON.parse(event.body || '{}') : (event.body || {});
  const headers = event.headers || {};
  const deviceId = headers['X-Device-Id'] || headers['x-device-id'] || '';
  const ua = headers['User-Agent'] || headers['user-agent'] || '';
  recordUsage(body, deviceId, ua);
  return jsonResponse(200, { ok: true });
}

async function currentUsage() {
  await usageQueue;
  try {
    const base = await loadUsage();
    const days = Object.assign({}, base.days);
    // 合并未落库增量（读数实时）
    for (const day of Object.keys(pendingUsage.days)) {
      const inc = pendingUsage.days[day];
      const cur = days[day] || { sourcePlays: {}, playFailures: {}, networkFailures: 0, networkFailureSources: {}, networkFailureReasons: {}, devices: [] };
      for (const [k, v] of Object.entries(inc.sourcePlays || {})) bump(cur.sourcePlays, k, v);
      for (const [k, v] of Object.entries(inc.playFailures || {})) bump(cur.playFailures, k, v);
      cur.networkFailures = (Number(cur.networkFailures) || 0) + (Number(inc.networkFailures) || 0);
      if (!cur.networkFailureSources) cur.networkFailureSources = {};
      if (!cur.networkFailureReasons) cur.networkFailureReasons = {};
      for (const [k, v] of Object.entries(inc.networkFailureSources || {})) bump(cur.networkFailureSources, k, v);
      for (const [k, v] of Object.entries(inc.networkFailureReasons || {})) bump(cur.networkFailureReasons, k, v);
      const set = new Set(Array.isArray(cur.devices) ? cur.devices : []);
      for (const h of inc.devices || []) set.add(h);
      cur.devices = Array.from(set);
      days[day] = cur;
    }
    const versions = Object.assign({}, base.versions);
    for (const [k, v] of Object.entries(pendingUsage.versions || {})) bump(versions, k, v);
    return { days, versions, startedAt: base.startedAt, error: lastUsageError };
  } catch (e) {
    return { days: {}, versions: {}, error: String(e.message || e).slice(0, 200) };
  }
}

// v2.4.4：设备摘要。原始 UUID 永不写盘、不出本机；只留 16 位 hex 摘要。
function hashDevice(raw) {
  if (!raw || typeof raw !== 'string') return '';
  try {
    return crypto.createHash('sha256').update(raw).digest('hex').slice(0, 16);
  } catch (e) {
    return '';
  }
}

function githubRequest(method, url, bodyObj) {
  return new Promise((resolve, reject) => {
    const headers = {
      'Accept': 'application/vnd.github+json',
      'User-Agent': 'TingYou-Update-Proxy/2.0',
      'X-GitHub-Api-Version': '2022-11-28'
    };
    if (GITHUB_TOKEN) headers['Authorization'] = 'Bearer ' + GITHUB_TOKEN;
    if (bodyObj) headers['Content-Type'] = 'application/json';
    const bodyText = bodyObj ? JSON.stringify(bodyObj) : null;
    if (bodyText) headers['Content-Length'] = Buffer.byteLength(bodyText);

    const req = https.request(url, { method, headers }, (res) => {
      const chunks = [];
      res.on('data', (c) => chunks.push(c));
      res.on('end', () => {
        const buf = Buffer.concat(chunks).toString('utf8');
        if (res.statusCode < 200 || res.statusCode >= 300) {
          const err = new Error(`GitHub ${method} ${res.statusCode}: ${buf.slice(0, 200)}`);
          err.status = res.statusCode;
          return reject(err);
        }
        try {
          resolve(buf ? JSON.parse(buf) : {});
        } catch (e) {
          reject(new Error('GitHub JSON parse failed: ' + e.message));
        }
      });
    });
    req.setTimeout(REQ_TIMEOUT_MS, () => req.destroy(new Error('GitHub request timeout')));
    req.on('error', reject);
    if (bodyText) req.write(bodyText);
    req.end();
  });
}

function defaultStats() {
  return {
    total: 0, days: {}, devices: {}, newDevices: {}, knownDevices: [],
    startedAt: new Date().toISOString(), sha: null
  };
}

async function loadStats() {
  try {
    const file = await githubRequest('GET', STATS_FILE_API + '?ref=' + STATS_BRANCH);
    const content = JSON.parse(Buffer.from(file.content || '', 'base64').toString('utf8'));
    return {
      total: Number(content.total) || 0,
      days: (content.days && typeof content.days === 'object') ? content.days : {},
      devices: (content.devices && typeof content.devices === 'object') ? content.devices : {},
      newDevices: (content.newDevices && typeof content.newDevices === 'object') ? content.newDevices : {},
      knownDevices: Array.isArray(content.knownDevices) ? content.knownDevices : [],
      startedAt: content.startedAt || new Date().toISOString(),
      sha: file.sha
    };
  } catch (e) {
    if (e.status === 404) return defaultStats();
    throw e;
  }
}

async function saveStats(snapshot) {
  let sha = snapshot.sha;
  try {
    const cur = await githubRequest('GET', STATS_FILE_API + '?ref=' + STATS_BRANCH);
    sha = cur.sha;
  } catch (e) {
    if (e.status !== 404) throw e;
    sha = null;
  }
  const payload = {
    message: 'chore: update proxy call stats',
    branch: STATS_BRANCH,
    content: Buffer.from(JSON.stringify({
      total: snapshot.total,
      days: snapshot.days,
      devices: snapshot.devices || {},
      newDevices: snapshot.newDevices || {},
      knownDevices: snapshot.knownDevices || [],
      startedAt: snapshot.startedAt,
      updatedAt: new Date().toISOString()
    }, null, 2)).toString('base64')
  };
  if (sha) payload.sha = sha;
  return githubRequest('PUT', STATS_FILE_API, payload);
}

// 把待写增量刷回 GitHub，串行执行。每次写前 GET 最新 sha，避免 409 冲突。
function flushStats() {
  writeQueue = writeQueue.then(async () => {
    // 写入目标是 proxy-stats 分支，不再触碰 main，因此无需发版窗口暂停开关。
    if (pendingDelta <= 0) return;
    const takeDelta = pendingDelta;
    const takeDays = Object.assign({}, pendingDays);
    const takeDevices = {};
    for (const d of Object.keys(pendingDevices)) {
      takeDevices[d] = new Set(pendingDevices[d]);
    }
    const takeKnown = new Set(pendingKnown);
    try {
      const base = await loadStats();
      const days = Object.assign({}, base.days);
      for (const d of Object.keys(takeDays)) {
        days[d] = (Number(days[d]) || 0) + takeDays[d];
      }
      // v2.4.4：合并设备摘要；按天去重得 DAU，按全量去重得累计设备数。
      const devices = Object.assign({}, base.devices);
      const newDevices = Object.assign({}, base.newDevices);
      const knownSet = new Set(base.knownDevices);
      for (const d of Object.keys(takeDevices)) {
        const set = new Set(Array.isArray(devices[d]) ? devices[d] : []);
        let added = 0;
        for (const h of takeDevices[d]) {
          set.add(h);
          if (!knownSet.has(h)) {
            knownSet.add(h);
            added += 1;
          }
        }
        devices[d] = Array.from(set);
        newDevices[d] = (Number(newDevices[d]) || 0) + added;
      }
      for (const h of takeKnown) knownSet.add(h);
      await saveStats({
        total: (Number(base.total) || 0) + takeDelta,
        days,
        devices,
        newDevices,
        knownDevices: Array.from(knownSet),
        startedAt: base.startedAt
      });
      pendingDelta -= takeDelta;
      for (const d of Object.keys(takeDays)) {
        pendingDays[d] = (pendingDays[d] || 0) - takeDays[d];
        if (pendingDays[d] <= 0) delete pendingDays[d];
      }
      for (const d of Object.keys(takeDevices)) {
        for (const h of takeDevices[d]) pendingDevices[d].delete(h);
        if (pendingDevices[d].size === 0) delete pendingDevices[d];
      }
      for (const h of takeKnown) pendingKnown.delete(h);
      lastWriteAt = Date.now();
      lastStatsError = null;
    } catch (e) {
      // 写失败时保留增量，下次再试；不影响主流程。
      lastStatsError = String(e.message || e).slice(0, 200);
    }
  }).catch(() => {});
  return writeQueue;
}

// 记录一次 /latest 调用。增量立即进内存，异步刷回 GitHub。
// rawDeviceId 为客户端上报的匿名 UUID；只取其 SHA-256 摘要入内存。
function recordCall(rawDeviceId) {
  try {
    const day = todayCN();
    pendingDelta += 1;
    pendingDays[day] = (pendingDays[day] || 0) + 1;
    const h = hashDevice(rawDeviceId);
    if (h) {
      if (!pendingDevices[day]) pendingDevices[day] = new Set();
      pendingDevices[day].add(h);
      pendingKnown.add(h);
    }
    flushStats();
  } catch (e) {
    lastStatsError = String(e.message || e).slice(0, 200);
  }
}

function fetchLatest() {
  return new Promise((resolve, reject) => {
    const headers = {
      'Accept': 'application/vnd.github+json',
      'User-Agent': 'TingYou-Update-Proxy/1.0',
      'X-GitHub-Api-Version': '2022-11-28'
    };
    if (GITHUB_TOKEN) headers['Authorization'] = 'Bearer ' + GITHUB_TOKEN;

    const req = https.get(GITHUB_API, { headers }, (res) => {
      const chunks = [];
      res.on('data', (c) => chunks.push(c));
      res.on('end', () => {
        const buf = Buffer.concat(chunks).toString('utf8');
        if (res.statusCode !== 200) {
          return reject(new Error(`GitHub ${res.statusCode}: ${buf.slice(0, 300)}`));
        }
        try {
          resolve(JSON.parse(buf));
        } catch (e) {
          reject(new Error('GitHub JSON parse failed: ' + e.message));
        }
      });
    });
    req.setTimeout(REQ_TIMEOUT_MS, () => req.destroy(new Error('GitHub request timeout')));
    req.on('error', reject);
  });
}

function slim(release) {
  return {
    tag_name: release.tag_name || '',
    name: release.name || '',
    body: release.body || '',
    html_url: release.html_url || '',
    published_at: release.published_at || '',
    assets: (release.assets || []).map((a) => ({
      name: a.name || '',
      browser_download_url: a.browser_download_url || '',
      size: a.size || 0
    })),
    // v2.2.2：附带音源配置。缓存命中/STALE 均由本函数产出，故三条路径都带字段。
    // 追加字段对旧版双端无害（它们只解析 tag/assets 等既有键）。
    source_config: SOURCE_CONFIG,
    gateway: GATEWAY_CONFIG
  };
}

// v2.4.1：读取 proxy-stats 分支的悦听索引文本 + version。
// version 用 commit 时间的 ISO 串（文件无独立版本字段，避免额外维护）。
let ytysxsIndexCache = { data: null, ts: 0 };
const YTYSXS_INDEX_CACHE_MS = 6 * 60 * 60 * 1000;
async function handleYtysxsIndex() {
  const now = Date.now();
  if (ytysxsIndexCache.data && now - ytysxsIndexCache.ts < YTYSXS_INDEX_CACHE_MS) {
    return jsonResponse(200, ytysxsIndexCache.data, { 'X-Cache': 'HIT' });
  }
  try {
    const file = await githubRequest('GET', YTYSXS_INDEX_API + '?ref=' + STATS_BRANCH);
    const content = Buffer.from(file.content || '', 'base64').toString('utf8');
    const lines = content.split('\n').filter(function (l) { return l.indexOf('|') > 0; });
    if (lines.length < 50) throw new Error('ytysxs index too small: ' + lines.length);
    const data = {
      version: String(file.sha || '').slice(0, 12),
      content: content,
      count: lines.length,
      updatedAt: new Date().toISOString(),
    };
    ytysxsIndexCache = { data: data, ts: now };
    return jsonResponse(200, data, { 'X-Cache': 'MISS' });
  } catch (e) {
    if (ytysxsIndexCache.data) {
      return jsonResponse(200, ytysxsIndexCache.data, {
        'X-Cache': 'STALE',
        'X-Upstream-Error': String(e.message || e).slice(0, 200),
      });
    }
    return jsonResponse(502, { error: String(e.message || e).slice(0, 300) });
  }
}

function jsonResponse(statusCode, payload, extraHeaders) {
  return {
    statusCode,
    headers: Object.assign(
      {
        'Content-Type': 'application/json; charset=utf-8',
        'Access-Control-Allow-Origin': '*',
        'Cache-Control': 'no-store'
      },
      extraHeaders || {}
    ),
    body: JSON.stringify(payload)
  };
}

function requestPath(event) {
  if (event && typeof event.path === 'string') return event.path;
  if (event && event.requestContext && typeof event.requestContext.path === 'string') return event.requestContext.path;
  return '/latest';
}

async function handleStats() {
  // 等待待写增量落库，保证读数与写入一致。
  await writeQueue;
  try {
    const base = await loadStats();
    const day = todayCN();
    const days = Object.assign({}, base.days);
    // v2.4.4：DAU/累计设备数含尚未落库的 pending 摘要，保证读数实时。
    const daySet = new Set(Array.isArray(base.devices[day]) ? base.devices[day] : []);
    if (pendingDevices[day]) {
      for (const h of pendingDevices[day]) daySet.add(h);
    }
    const totalSet = new Set(base.knownDevices);
    for (const h of pendingKnown) totalSet.add(h);
    return jsonResponse(200, {
      total: Number(base.total) || 0,
      today: Number(days[day]) || 0,
      todayDate: day,
      days,
      dau: daySet.size,
      newDevices: Number(base.newDevices[day]) || 0,
      totalDevices: totalSet.size,
      startedAt: base.startedAt,
      pending: pendingDelta,
      lastWriteAt: lastWriteAt ? new Date(lastWriteAt).toISOString() : null,
      error: lastStatsError,
      usage: await currentUsage(),
      source: 'github://' + REPO_OWNER + '/' + REPO_NAME + '/' + STATS_BRANCH + '/' + STATS_PATH
    });
  } catch (e) {
    return jsonResponse(200, {
      total: 0,
      today: 0,
      todayDate: todayCN(),
      days: {},
      dau: 0,
      newDevices: 0,
      totalDevices: 0,
      startedAt: new Date().toISOString(),
      pending: pendingDelta,
      degraded: true,
      error: String(e.message || e).slice(0, 200),
      usage: { days: {}, versions: {} }
    });
  }
}

exports.main = async function main(event) {
  const path = requestPath(event);
  if (path === '/stats' || path === '/stats/') {
    return handleStats();
  }
  // v2.4.6：匿名使用统计上报（POST 增量）；GET 仅回状态，不计数。
  if (path === '/usage' || path === '/usage/') {
    if (event && event.httpMethod === 'POST') return handleUsage(event);
    return jsonResponse(200, { ok: true, usage: await currentUsage() });
  }
  // v2.4.1：悦听索引远程更新（不计入 /latest 调用量统计）。
  if (path === '/ytysxs-index' || path === '/ytysxs-index/') {
    return handleYtysxsIndex();
  }

  recordCall(event && event.deviceId);

  const now = Date.now();
  if (cache.data && now - cache.ts < CACHE_TTL_MS) {
    return jsonResponse(200, cache.data, { 'X-Cache': 'HIT', 'X-Cache-Age': String(Math.floor((now - cache.ts) / 1000)) });
  }

  try {
    const data = slim(await fetchLatest());
    cache = { data, ts: now };
    return jsonResponse(200, data, { 'X-Cache': 'MISS' });
  } catch (e) {
    if (cache.data) {
      return jsonResponse(200, cache.data, {
        'X-Cache': 'STALE',
        'X-Cache-Age': String(Math.floor((now - cache.ts) / 1000)),
        'X-Upstream-Error': String(e.message || e).slice(0, 200)
      });
    }
    return jsonResponse(502, { error: String(e.message || e).slice(0, 300) });
  }
};

exports._resetCache = function () { cache = { data: null, ts: 0 }; };
exports._fetchLatest = fetchLatest;
exports._slim = slim;
exports._recordCall = recordCall;
exports._hashDevice = hashDevice;
exports._handleStats = handleStats;
exports._handleYtysxsIndex = handleYtysxsIndex;
exports._recordUsage = recordUsage;
exports._currentUsage = currentUsage;
