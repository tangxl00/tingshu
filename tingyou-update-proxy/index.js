'use strict';

// 听书 · 检查更新 API 代理（腾讯云 SCF / Node.js 18）
// 作用：集中一个独占出口 IP 请求 GitHub API，带 token 提额，结果缓存 10 分钟。
// App 端只访问本函数，不再直连 api.github.com，从根本上规避共享 NAT 出口的 403。
//
// v2.7.4：设备与用量数据只允许读写独立私有仓库。未配置时，版本检查和索引照常工作。

const https = require('https');
const crypto = require('crypto');

const REPO_OWNER = 'tangxl00';
const REPO_NAME = 'tingshu';
const GITHUB_API = `https://api.github.com/repos/${REPO_OWNER}/${REPO_NAME}/releases/latest`;
const GITHUB_TOKEN = process.env.GITHUB_TOKEN || '';
const CACHE_TTL_MS = 10 * 60 * 1000;
const REQ_TIMEOUT_MS = 8000;
const UPDATE_GRACE_MS = 72 * 60 * 60 * 1000;

const STATS_PATH = 'stats/proxy-count.json';
const STATS_REPOSITORY = (process.env.STATS_REPOSITORY || '').trim();
const STATS_TOKEN = (process.env.STATS_GITHUB_TOKEN || '').trim();
const statsConfigured = Boolean(STATS_TOKEN) &&
  STATS_REPOSITORY.startsWith(REPO_OWNER + '/') &&
  /^[a-zA-Z0-9_-][a-zA-Z0-9_.-]{0,99}$/.test(STATS_REPOSITORY.slice(REPO_OWNER.length + 1)) &&
  STATS_REPOSITORY.toLowerCase() !== REPO_OWNER + '/' + REPO_NAME;

// v2.4.1：悦听索引仍从公开仓库的 proxy-stats 分支读取。
// 换索引只推该分支文件，已安装用户冷启动每日检查即自动更新，无需发版。
// App 拉到后写本地覆盖索引；失败/缺失回退随包 ytysxs_index.txt。
const YTYSXS_INDEX_PATH = 'stats/ytysxs_index.txt';
const YTYSXS_INDEX_BRANCH = 'proxy-stats';
const YTYSXS_INDEX_API = `https://api.github.com/repos/${REPO_OWNER}/${REPO_NAME}/contents/${YTYSXS_INDEX_PATH}`;

// v2.4.6：匿名使用统计（音源分布 / 播放失败 / 网络失败 / 版本分布）。
// 设备摘要仍可跨天关联，只允许存放在受限的私有仓库中。
const USAGE_PATH = 'stats/usage-stats.json';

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

// 同一实例按文件串行写入。跨实例同时修改时从新版本重算，避免陈旧快照覆盖其他增量。
let pending = emptyBatch();
let pendingUsage = emptyBatch();
let writeQueue = Promise.resolve();
let usageQueue = Promise.resolve();
let lastStatsError = null;
let lastUsageError = null;
let lastWriteAt = 0;

function emptyBatch() {
  return { total: 0, days: {}, devices: {}, versions: {}, migrations: new Map() };
}

function todayCN() {
  return new Date(Date.now() + 8 * 3600 * 1000).toISOString().slice(0, 10);
}

const V4 = /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
const V8 = /^[0-9a-f]{8}-[0-9a-f]{4}-8[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/;
function deviceHash(batch, rawDeviceId, alias) {
  if (typeof rawDeviceId !== 'string' || !(V4.test(rawDeviceId) || V8.test(rawDeviceId))) return '';
  // 旧版 UUID 的大小写参与过摘要，不能改写。迁移关系只在本次待写批次中保留。
  const hash = hashDevice(rawDeviceId);
  if (V4.test(rawDeviceId) && typeof alias === 'string' && V8.test(alias)) {
    const derived = hashDevice(alias);
    batch.migrations.set(hash, derived);
    return derived;
  }
  return hash;
}

function uniqueDevices(ids, migrations) {
  return [...new Set((Array.isArray(ids) ? ids : []).map(id => migrations.get(id) || id))];
}

async function writeBatch(load, merge, save, batch) {
  for (let retry = 0; ; retry++) {
    const base = await load();
    merge(base, batch);
    try {
      return await save(base);
    } catch (e) {
      if (retry >= 2 || !(e.status === 409 || (e.status === 422 && !base.sha))) throw e;
    }
  }
}

class StorageUnavailable extends Error {}

async function statsRequest(method, path, body) {
  if (!statsConfigured) throw new StorageUnavailable();
  const repo = 'https://api.github.com/repos/' + STATS_REPOSITORY;
  // A branch in a public repository is also public. Recheck visibility before
  // every write, including retries, and never follow redirects or fall back.
  let meta;
  try {
    meta = await githubRequest('GET', repo, null, STATS_TOKEN);
  } catch {
    // A missing repository must not be mistaken for a missing data file.
    throw new StorageUnavailable();
  }
  if (meta?.private !== true || meta.visibility !== 'private' ||
      meta.full_name !== STATS_REPOSITORY) throw new StorageUnavailable();
  return githubRequest(method, repo + '/contents/' + path, body, STATS_TOKEN);
}

async function loadUsage() {
  try {
    const file = await statsRequest('GET', USAGE_PATH);
    const data = JSON.parse(Buffer.from(file.content || '', 'base64').toString('utf8'));
    return {
      days: data.days || {}, versions: data.versions || {}, sha: file.sha,
      startedAt: data.startedAt || new Date().toISOString(), updatedAt: data.updatedAt || null
    };
  } catch (e) {
    if (e.status !== 404) throw e;
    return { days: {}, versions: {}, startedAt: new Date().toISOString(), updatedAt: null };
  }
}

async function saveUsage(snapshot) {
  const { days, versions, startedAt, sha } = snapshot;
  return statsRequest('PUT', USAGE_PATH, {
    message: 'chore: update usage counts', sha,
    content: Buffer.from(JSON.stringify({
      days, versions, startedAt, updatedAt: new Date().toISOString()
    }, null, 2)).toString('base64')
  });
}

function emptyUsageDay() {
  return { sourcePlays: {}, playFailures: {}, networkFailures: 0,
    networkFailureSources: {}, networkFailureReasons: {}, devices: [] };
}

// 不接收任意文本维度。未识别的分类统一合计。
const categories = {
  sourcePlays: new Set(['tingyou', 'bili', 'import', 'ytysxs', 'qingting', 'ximalaya',
    'wuyu_qingting', 'tingyou_web', 'children', 'tingyou_ximalaya', 'tingyou_qingting']),
  playFailures: new Set(['PAID', 'NETWORK', 'PLAYBACK']),
  networkFailureSources: new Set(['cloud', 'github', 'proxy', 'unknown']),
  networkFailureReasons: new Set(['timeout', 'network', 'http_403', 'http_4xx', 'http_5xx', 'parse'])
};
function count(n) {
  return Number.isSafeInteger(n) && n > 0 ? n : 0;
}

function addCounts(target, inc) {
  for (const [key, permitted] of Object.entries(categories)) {
    const dest = target[key] ||= {};
    for (const [name, value] of Object.entries(inc[key] || {})) {
      const code = permitted.has(name) ? name : 'other';
      if (count(value)) dest[code] = count(dest[code]) + value;
    }
  }
  target.networkFailures = count(target.networkFailures) + count(inc.networkFailures);
}

function mergeUsage(base, batch) {
  for (const [day, inc] of Object.entries(batch.days)) {
    const current = base.days[day] ||= emptyUsageDay();
    addCounts(current, inc);
    current.devices = [...new Set([...(current.devices || []), ...inc.devices])];
  }
  if (batch.migrations.size) {
    for (const value of Object.values(base.days)) {
      value.devices = uniqueDevices(value.devices, batch.migrations);
    }
  }
  for (const [version, amount] of Object.entries(batch.versions)) {
    base.versions[version] = count(base.versions[version]) + amount;
  }
}

function recordUsage(body, rawDeviceId, userAgent, alias) {
  if (!statsConfigured) return;
  const id = deviceHash(pendingUsage, rawDeviceId, alias);
  if (!id) return;
  const d = pendingUsage.days[todayCN()] ||= emptyUsageDay();
  addCounts(d, body || {});
  if (!d.devices.includes(id)) d.devices.push(id);
  const version = String(userAgent || '').match(/^TingYou\/([0-9.]+)(?:\s|$)/);
  if (version && /^\d{1,5}\.\d{1,5}\.\d{1,5}$/.test(version[1])) {
    const v = version[1];
    pendingUsage.versions[v] = count(pendingUsage.versions[v]) + 1;
  }
  usageQueue = usageQueue.then(async () => {
    const batch = pendingUsage;
    if (Object.keys(batch.days).length === 0) return;
    pendingUsage = emptyBatch();
    try {
      await writeBatch(loadUsage, mergeUsage, saveUsage, batch);
      lastUsageError = null;
    } catch (e) {
      lastUsageError = '使用数据暂未写入';
      if (e instanceof StorageUnavailable) return;
      mergeUsage(pendingUsage, batch);
      for (const [old, next] of batch.migrations) pendingUsage.migrations.set(old, next);
    }
  });
}

async function handleUsage(event) {
  let body = event.body;
  if (typeof body === 'string') {
    try { body = JSON.parse(body); } catch { return jsonResponse(400, { ok: false }); }
  }
  const headers = event.headers || {};
  recordUsage(body, headers['X-Device-Id'] || headers['x-device-id'],
    headers['User-Agent'] || headers['user-agent'], headers['X-Device-Alias'] || headers['x-device-alias']);
  return jsonResponse(200, { ok: true });
}

async function currentUsage() {
  await usageQueue;
  try {
    const base = await loadUsage();
    mergeUsage(base, pendingUsage);
    const days = {};
    for (const [date, d] of Object.entries(base.days)) {
      // 只返回汇总，历史摘要也不下发给网页。
      const { sourcePlays, playFailures, networkFailures, networkFailureSources, networkFailureReasons } = d;
      days[date] = { sourcePlays, playFailures, networkFailures, networkFailureSources,
        networkFailureReasons, deviceCount: new Set(d.devices || []).size };
    }
    return { days, versions: base.versions, startedAt: base.startedAt, updatedAt: base.updatedAt, error: lastUsageError };
  } catch {
    return { days: {}, versions: {}, error: '使用数据暂时不可用' };
  }
}

// 原始应用标识仅在请求处理时计算摘要，不写入文件。
function hashDevice(raw) {
  if (!raw || typeof raw !== 'string') return '';
  try {
    return crypto.createHash('sha256').update(raw).digest('hex').slice(0, 16);
  } catch (e) {
    return '';
  }
}

function githubRequest(method, url, bodyObj, token = GITHUB_TOKEN) {
  return new Promise((resolve, reject) => {
    const headers = {
      'Accept': 'application/vnd.github+json',
      'User-Agent': 'TingYou-Update-Proxy/2.0',
      'X-GitHub-Api-Version': '2022-11-28'
    };
    if (token) headers['Authorization'] = 'Bearer ' + token;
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
          reject(new Error('GitHub JSON parse failed'));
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
    const file = await statsRequest('GET', STATS_PATH);
    const content = JSON.parse(Buffer.from(file.content || '', 'base64').toString('utf8'));
    return {
      total: Number(content.total) || 0,
      days: (content.days && typeof content.days === 'object') ? content.days : {},
      devices: (content.devices && typeof content.devices === 'object') ? content.devices : {},
      newDevices: (content.newDevices && typeof content.newDevices === 'object') ? content.newDevices : {},
      knownDevices: Array.isArray(content.knownDevices) ? content.knownDevices : [],
      startedAt: content.startedAt || new Date().toISOString(),
      updatedAt: content.updatedAt || null,
      sha: file.sha
    };
  } catch (e) {
    if (e.status === 404) return defaultStats();
    throw e;
  }
}

async function saveStats(snapshot) {
  const sha = snapshot.sha;
  const payload = {
    message: 'chore: update proxy call stats',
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
  return statsRequest('PUT', STATS_PATH, payload);
}

function mergeStats(base, batch) {
  base.total += batch.total;
  for (const [day, n] of Object.entries(batch.days)) {
    base.days[day] = count(base.days[day]) + n;
  }

  // 以最早出现日决定新增。若迁移前两个摘要都出现过，合并后只计最早一天。
  const original = new Set(Object.values(base.devices).flat());
  const known = new Set(uniqueDevices(base.knownDevices.filter(id => !original.has(id)), batch.migrations));
  for (const [day, ids] of Object.entries(batch.devices)) {
    base.devices[day] = [...(base.devices[day] || []), ...ids];
  }
  for (const day of Object.keys(base.devices).sort()) {
    const ids = uniqueDevices(base.devices[day], batch.migrations);
    base.devices[day] = ids;
    const before = known.size;
    for (const id of ids) known.add(id);
    base.newDevices[day] = known.size - before;
  }
  base.knownDevices = [...known];
}

function recordCall(rawDeviceId, alias) {
  if (!statsConfigured) return;
  const day = todayCN();
  pending.total += 1;
  pending.days[day] = count(pending.days[day]) + 1;
  const id = deviceHash(pending, rawDeviceId, alias);
  if (id) (pending.devices[day] ||= new Set()).add(id);
  writeQueue = writeQueue.then(async () => {
    const batch = pending;
    if (!batch.total) return;
    pending = emptyBatch();
    try {
      await writeBatch(loadStats, mergeStats, saveStats, batch);
      lastStatsError = null;
      lastWriteAt = Date.now();
    } catch (e) {
      lastStatsError = '设备数据暂未写入';
      if (e instanceof StorageUnavailable) return;
      pending.total += batch.total;
      for (const [date, n] of Object.entries(batch.days)) {
        pending.days[date] = count(pending.days[date]) + n;
      }
      for (const [date, ids] of Object.entries(batch.devices)) {
        const dest = pending.devices[date] ||= new Set();
        for (const hash of ids) dest.add(hash);
      }
      for (const [old, next] of batch.migrations) pending.migrations.set(old, next);
    }
  });
}

function deviceMetrics(base, day) {
  const daySet = new Set(base.devices[day] || []);
  const totalSet = new Set(base.knownDevices);
  const since = Object.keys(base.devices).filter(date => base.devices[date].length).sort()[0] || null;
  const week = new Set();
  const trend = [];
  const midnight = Date.parse(day + 'T00:00:00Z');
  for (let i = 6; i >= 0; --i) {
    const date = new Date(midnight - i * 86400000).toISOString().slice(0, 10);
    if (!since || date < since) continue;
    const ids = base.devices[date] || [];
    for (const id of ids) week.add(id);
    trend.push({ date, active: ids.length, newDevices: count(base.newDevices[date]) });
  }
  return {
    dau: daySet.size, totalDevices: totalSet.size, newDevices: count(base.newDevices[day]),
    deviceStatsSince: since, active7d: trend.length === 7 ? week.size : null, deviceTrend: trend
  };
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
          reject(new Error('GitHub JSON parse failed'));
        }
      });
    });
    req.setTimeout(REQ_TIMEOUT_MS, () => req.destroy(new Error('GitHub request timeout')));
    req.on('error', reject);
  });
}

// 只缓存发布元数据。每次响应重新计算服务器时间及各平台策略，空策略明确放行。
function releaseResponse(release, now, stale = false) {
  const policy = {};
  const response = { ...release, server_time: new Date(now).toISOString(), update_policy: policy };
  if (stale || release.draft !== false || release.prerelease !== false) return response;

  const { tag_name: tag, published_at: timestamp } = release;
  if (typeof tag !== 'string' || !/^v(?:0|[1-9]\d{0,4})(?:\.(?:0|[1-9]\d{0,4})){2}$/.test(tag) ||
      typeof timestamp !== 'string' || !/^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$/.test(timestamp)) return response;
  const published = Date.parse(timestamp);
  // 排除无效日期被自动进位、未来时间以及非正式发布。
  if (!Number.isFinite(published) || published > now ||
      new Date(published).toISOString().replace('.000Z', 'Z') !== timestamp) return response;

  const version = tag.slice(1);
  const prefix = 'https://github.com/' + REPO_OWNER + '/' + REPO_NAME + '/releases/download/' + tag + '/';
  const rule = { minimum_version: version, enforce_at: new Date(published + UPDATE_GRACE_MS).toISOString() };
  const ipaPrefix = 'TingYou-unsigned-' + version;
  for (const asset of release.assets) {
    if (asset.state !== 'uploaded' || !Number.isSafeInteger(asset.size) || asset.size <= 0 ||
        typeof asset.name !== 'string' || asset.browser_download_url !== prefix + asset.name) continue;
    if (asset.name === 'tingyou-android-release.apk' && process.env.FORCE_UPDATE_ANDROID !== 'off') {
      policy.android = rule;
    }
    if (asset.name.startsWith(ipaPrefix) && /^(?:-[1-9]\d{0,9})?\.ipa$/.test(asset.name.slice(ipaPrefix.length)) &&
        process.env.FORCE_UPDATE_IOS !== 'off') {
      policy.ios = rule;
    }
  }
  return response;
}

function slim(release) {
  return {
    draft: release.draft,
    prerelease: release.prerelease,
    tag_name: release.tag_name || '',
    name: release.name || '',
    body: release.body || '',
    html_url: release.html_url || '',
    published_at: release.published_at || '',
    assets: (release.assets || []).map((a) => ({
      name: a.name || '',
      state: a.state,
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
    const file = await githubRequest('GET', YTYSXS_INDEX_API + '?ref=' + YTYSXS_INDEX_BRANCH);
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
    mergeStats(base, pending);
    return jsonResponse(200, {
      total: base.total,
      today: count(base.days[day]),
      todayDate: day,
      days: base.days,
      ...deviceMetrics(base, day),
      updatedAt: base.updatedAt || null,
      latestVersion: cache.data ? cache.data.tag_name : null,
      startedAt: base.startedAt,
      pending: pending.total,
      lastWriteAt: lastWriteAt ? new Date(lastWriteAt).toISOString() : null,
      error: lastStatsError,
      usage: await currentUsage()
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
      pending: pending.total,
      degraded: true,
      error: '设备数据暂时不可用',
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

  recordCall(event && event.deviceId, event && event.deviceAlias);

  const now = Date.now();
  if (cache.data && now >= cache.ts && now - cache.ts < CACHE_TTL_MS) {
    return jsonResponse(200, releaseResponse(cache.data, now), {
      'X-Cache': 'HIT', 'X-Cache-Age': String(Math.floor((now - cache.ts) / 1000))
    });
  }

  try {
    const data = slim(await fetchLatest());
    const fetchedAt = Date.now();
    cache = { data, ts: fetchedAt };
    return jsonResponse(200, releaseResponse(data, fetchedAt), { 'X-Cache': 'MISS' });
  } catch (e) {
    if (cache.data) {
      return jsonResponse(200, releaseResponse(cache.data, Date.now(), true), {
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
