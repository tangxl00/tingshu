'use strict';

// 听书 · 检查更新 API 代理（腾讯云 SCF / Node.js 18）
// 作用：集中一个独占出口 IP 请求 GitHub API，带 token 提额，结果缓存 10 分钟。
// App 端只访问本函数，不再直连 api.github.com，从根本上规避共享 NAT 出口的 403。
//
// v2 新增：调用量统计。计数持久化到 GitHub 仓库 stats/proxy-count.json。
// GitHub 文件是唯一真源；每次 /latest 累加增量，串行化写回，/stats 读真源。
// v3：计数写入迁到独立分支 proxy-stats，main 不再产生计数 commit，彻底与 CI 解耦。

const https = require('https');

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

// v2.2.6：唔语付费网关配置下发（与双端 GatewayConfig 同构）。
// 网关接口改版频繁（HTTP→HTTPS、/bp/url2 已 404），且签名脚本随旧工作区丢失，
// 故接口细节全部云端配置、不写死在 App。抓包确认新路径/参数/响应字段后，
// 只改这里并重新部署云函数即可生效，无需重发 App；token 由用户深链写入。
// 默认 enabled=false：未抓包确认前不发起任何网关请求，付费章节维持原提示。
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
let writeQueue = Promise.resolve();
let lastStatsError = null;
let lastWriteAt = 0;

function todayCN() {
  return new Date(Date.now() + 8 * 3600 * 1000).toISOString().slice(0, 10);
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
  return { total: 0, days: {}, startedAt: new Date().toISOString(), sha: null };
}

async function loadStats() {
  try {
    const file = await githubRequest('GET', STATS_FILE_API + '?ref=' + STATS_BRANCH);
    const content = JSON.parse(Buffer.from(file.content || '', 'base64').toString('utf8'));
    return {
      total: Number(content.total) || 0,
      days: (content.days && typeof content.days === 'object') ? content.days : {},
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
    try {
      const base = await loadStats();
      const days = Object.assign({}, base.days);
      for (const d of Object.keys(takeDays)) {
        days[d] = (Number(days[d]) || 0) + takeDays[d];
      }
      await saveStats({
        total: (Number(base.total) || 0) + takeDelta,
        days,
        startedAt: base.startedAt
      });
      pendingDelta -= takeDelta;
      for (const d of Object.keys(takeDays)) {
        pendingDays[d] = (pendingDays[d] || 0) - takeDays[d];
        if (pendingDays[d] <= 0) delete pendingDays[d];
      }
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
function recordCall() {
  try {
    const day = todayCN();
    pendingDelta += 1;
    pendingDays[day] = (pendingDays[day] || 0) + 1;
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
    return jsonResponse(200, {
      total: Number(base.total) || 0,
      today: Number(days[day]) || 0,
      todayDate: day,
      days,
      startedAt: base.startedAt,
      pending: pendingDelta,
      lastWriteAt: lastWriteAt ? new Date(lastWriteAt).toISOString() : null,
      error: lastStatsError,
      source: 'github://' + REPO_OWNER + '/' + REPO_NAME + '/' + STATS_BRANCH + '/' + STATS_PATH
    });
  } catch (e) {
    return jsonResponse(200, {
      total: 0,
      today: 0,
      todayDate: todayCN(),
      days: {},
      startedAt: new Date().toISOString(),
      pending: pendingDelta,
      degraded: true,
      error: String(e.message || e).slice(0, 200)
    });
  }
}

exports.main = async function main(event) {
  const path = requestPath(event);
  if (path === '/stats' || path === '/stats/') {
    return handleStats();
  }

  recordCall();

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
exports._handleStats = handleStats;
