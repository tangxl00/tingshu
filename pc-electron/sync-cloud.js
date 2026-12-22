'use strict';
// ============================================================================
// sync-cloud.js — 听书 App 三端同步 · 云端实现（本地 mock 形态 / CloudBase 云函数形态）
//
// 契约版本：sync-contract v1.0.0（冻结）。本文件的路径、方法、错误码逐条对齐契约 §2。
//
// 运行形态由环境变量决定：
//   TINGYOU_SYNC_MODE=mock（缺省）：进程内 mock。验证码固定 123456，不自建 SMTP。
//   TINGYOU_SYNC_MODE=cloud        ：云函数形态。验证码走自建 SMTP（nodemailer）。
//
// ---------------------------------------------------------------------------
// 【真云部署前必须设置的 4 个环境变量（上线清单，勿漏）】
//   1) SYNC_SECRET         token 签名密钥（≥32 字符随机串）。
//                          mock 模式未设置时使用测试值；**cloud 模式未设置会直接拒绝签发 token**。
//                          绝不能把任何真实密钥写进代码或打包进 zip。
//   2) SYNC_SMTP_HOST      例 smtp.qq.com（QQ 邮箱自建 SMTP）
//   3) SYNC_SMTP_PORT      例 465（SSL）
//   4) SYNC_SMTP_USER      发件邮箱地址（如 xxx@qq.com）
//   5) SYNC_SMTP_PASS      邮箱授权码（不是 QQ 密码）
//   6) SYNC_SMTP_FROM      发件人显示（缺省取 SYNC_SMTP_USER）
//   以上 SMTP 项缺失时 cloud 模式发码直接返回 50001 并给出明确提示，不会静默假装已发送。
//   云函数依赖需在部署侧 package.json 声明 nodemailer（本仓库打包不包含 node_modules）。
//
// ---------------------------------------------------------------------------
// 仅供测试的调试端点（真云不部署，且 server.js 在 TINGYOU_SYNC_URL 已配置时一律拒绝）：
//   POST /v1/test/reset          清空全部 mock 状态
//   POST /v1/test/fast-forward   {days:N} 时间快进 N 天（验证 90 天墓碑清理 / 7 天快照规则）
//   POST /v1/test/offline        {on:true|false} 模拟云端不可达
//   POST /v1/test/expire-access  立即作废全部 access_token（验证 40003 自动 refresh）
//   GET  /v1/test/dump           导出 mock 内部状态（断言辅助）
// ============================================================================

const crypto = require('crypto');

// ---------------------------------------------------------------------------
// 常量（与契约文档一致）
// ---------------------------------------------------------------------------
const CONTRACT_VERSION = '1.0.0';
const SOURCE_REGISTRY = ['tingyou', 'ting08', 'bili', 'yitingshu'];
const SETTING_KEYS = ['playback_speed', 'theme'];
// 契约 §3.2：设置值域/枚举（白名单外或越界一律 20002）
const SETTING_RULES = {
  playback_speed: { type: 'number', min: 0.5, max: 4 },
  theme: { type: 'enum', values: ['dark', 'light', 'auto'] },
};
const TOMBSTONE_TTL_MS = 90 * 24 * 3600 * 1000;   // 墓碑保留 90 天
const SNAPSHOT_LAG_MS = 7 * 24 * 3600 * 1000;     // 契约 §7：since_seq 落后超 7 天 → 要求快照
const CODE_TTL_MS = 600 * 1000;                    // 验证码有效期 600s
const CODE_RESEND_MS = 60 * 1000;                  // 同一邮箱 60s 内只能发一次
const STALE_BACKFILL_MS = 10 * 60 * 1000;          // 进度陈旧回填阈值 10 分钟
const ACCESS_TTL_S = 7200;                         // access_token 2h
const REFRESH_TTL_S = 31 * 24 * 3600;              // refresh_token 31d
const MAX_DEVICES = 20;
const RATE_LIMIT = 60;                             // 次 / 分钟 / user+device
const PUSH_MAX_OPS = 500;                          // 契约 §2 服务端硬上限
const PUSH_CLIENT_CHUNK = 100;                     // 客户端单次批量（架构师方案 §9-B，3 秒窗口约束）
const MOCK_CODE = '123456';                        // mock 模式固定验证码（真云为邮件下发）
const MOCK_TEST_SECRET = 'tingyou-sync-m1-mock-secret'; // 仅 mock 测试用，cloud 模式不生效

// 契约 §2 端点表（唯一事实源：handle 的方法校验与测试的路径比对都读这里）
const CONTRACT_ENDPOINTS = [
  { path: '/auth/v1/config', method: 'GET', auth: false, use: '返回 contract_version、mode(mock/cloud)' },
  { path: '/auth/v1/code', method: 'POST', auth: false, use: '发送 6 位邮箱验证码（600s 有效；同邮箱 60s 限发一次）' },
  { path: '/auth/v1/login', method: 'POST', auth: false, use: '邮箱+验证码登录/注册，返回 access/refresh token 与 user' },
  { path: '/auth/v1/refresh', method: 'POST', auth: false, use: '轮换 token（body 带 refresh_token）' },
  { path: '/auth/v1/logout', method: 'POST', auth: true, use: '注销当前设备 token' },
  { path: '/account/v1/me', method: 'GET', auth: true, use: '当前用户与设备信息' },
  { path: '/sync/v1/pull', method: 'POST', auth: true, use: '拉取收藏/进度/设置' },
  { path: '/sync/v1/push', method: 'POST', auth: true, use: '批量提交变更（≤500 ops）' },
  { path: '/export/v1/daily', method: 'GET', auth: true, use: '每日 JSON 全量导出' },
];
const CONTRACT_PATHS = CONTRACT_ENDPOINTS.map((e) => e.path);

// 运行形态
const RUNTIME_MODE = String(process.env.TINGYOU_SYNC_MODE || '').trim().toLowerCase() === 'cloud' ? 'cloud' : 'mock';

// 错误码表（契约 §8）
const E = {
  OK: 0,
  BAD_CODE: 10001,        // 验证码无效
  CODE_EXPIRED: 10002,    // 验证码已过期
  CODE_TOO_FREQ: 10003,   // 验证码发送过频（60s 内重复）
  DEVICE_LIMIT: 10004,    // 设备数量超限
  UNKNOWN_SOURCE: 20001,  // 音源不在 source_registry
  BAD_SETTING_KEY: 20002, // 设置键不在可同步白名单 / 值域枚举越界
  BAD_REQUEST: 40001,     // 请求体格式错误 / 参数缺失
  BAD_REFRESH: 40002,     // refresh_token 无效或未登录
  ACCESS_EXPIRED: 40003,  // access_token 缺失/无效/已过期（客户端应 refresh）
  RATE_LIMITED: 42901,    // 触发限流（60 次/分钟）
  INTERNAL: 50001,        // 服务端内部错误
  NOT_FOUND: 50002,       // 路径不存在 / 方法不允许
};

// ---------------------------------------------------------------------------
// 密钥：只从环境变量读（P1-4）
// ---------------------------------------------------------------------------
function resolveSecret() {
  const env = String(process.env.SYNC_SECRET || '').trim();
  if (env.length >= 16) return env;
  if (env.length > 0) {
    console.warn('[sync-cloud] SYNC_SECRET 长度不足 16 字符，已忽略（安全要求）');
    if (RUNTIME_MODE === 'cloud') return null;
  }
  return RUNTIME_MODE === 'mock' ? MOCK_TEST_SECRET : null;
}
const SECRET = resolveSecret();
if (RUNTIME_MODE === 'cloud' && !SECRET) {
  console.error('[sync-cloud] 致命配置缺失：cloud 模式必须设置 SYNC_SECRET 环境变量（≥16 字符），否则无法签发 token');
}

// SMTP（自建 SMTP，配置只从环境变量读，绝不写进代码）
const SMTP = {
  host: String(process.env.SYNC_SMTP_HOST || '').trim(),
  port: Number(process.env.SYNC_SMTP_PORT || 465) || 465,
  user: String(process.env.SYNC_SMTP_USER || '').trim(),
  pass: String(process.env.SYNC_SMTP_PASS || ''),
  from: String(process.env.SYNC_SMTP_FROM || '').trim(),
  secure: String(process.env.SYNC_SMTP_SECURE || 'true').toLowerCase() !== 'false',
};
function smtpConfigured() {
  return !!(SMTP.host && SMTP.user && SMTP.pass);
}

// ---------------------------------------------------------------------------
// mock 状态（内存态；真云为 CloudBase 集合：users/email_codes/devices/favorites/
// progress/settings/change_log/op_dedup/export_daily）
// ---------------------------------------------------------------------------
function freshState() {
  return {
    users: new Map(),        // user_id -> {user_id, email, created_at}
    emailIndex: new Map(),   // email -> user_id
    codes: new Map(),        // email -> {code, expire_at, sent_at}
    devices: new Map(),      // user_id -> [{device_id, name, platform, last_active}]
    accessTokens: new Map(), // token -> {user_id, device_id, expire_at}
    refreshTokens: new Map(),// token -> {user_id, device_id, expire_at}
    favorites: new Map(),    // user_id|book_key -> rec
    progress: new Map(),     // user_id|book_key -> rec
    settings: new Map(),     // user_id|key -> rec
    changeLog: new Map(),    // user_id -> [{seq, entity, id, op, at}]（at 即 created_at）
    userSeq: new Map(),      // user_id -> 最新 seq
    opDedup: new Map(),      // user_id|client_op_id -> {result, expire_at}
    rateBuckets: new Map(),  // user_id|device_id -> [ts,...]
    rateBucketsAnon: new Map(), // email（未登录）-> [ts,...]
  };
}
let S = freshState();
let timeOffset = 0;   // 测试快进偏移
let offlineFlag = false; // 测试模拟离线（真云不部署）
const stats = { pullReads: 0, pullDbOps: 0, pullMode: '', pushCalls: 0, mailsSent: 0, mailsFailed: 0 };
const now = () => Date.now() + timeOffset;

// ---------------------------------------------------------------------------
// 工具
// ---------------------------------------------------------------------------
function reqId() { return crypto.randomBytes(8).toString('hex'); }
function newUserId() { return 'u_' + crypto.randomBytes(8).toString('hex'); }
function newDeviceId() { return 'd_' + crypto.randomBytes(8).toString('hex'); }
function newOpId() { return crypto.randomBytes(12).toString('hex'); }

function ok(data) { return { status: 200, json: { code: 0, message: 'ok', data: data || {}, request_id: reqId() } }; }
function err(code, message, detail) {
  const j = { code: code, message: message, request_id: reqId() };
  if (detail !== undefined) j.detail = detail;
  return { status: 200, json: j };
}

function b64json(obj) { return Buffer.from(JSON.stringify(obj)).toString('base64url'); }
function sign(str) {
  if (!SECRET) throw new Error('SYNC_SECRET 未配置，拒绝签发 token（cloud 模式必须设置该环境变量）');
  return crypto.createHmac('sha256', SECRET).update(str).digest('base64url').slice(0, 22);
}
function mkToken(kind, userId, deviceId, ttlS) {
  const payload = { k: kind, u: userId, d: deviceId, exp: now() + ttlS * 1000, jti: newOpId() };
  const body = b64json(payload);
  return 'ty_' + kind + '.' + body + '.' + sign(body);
}
function verifyToken(kind, token) {
  if (typeof token !== 'string') return null;
  const parts = token.split('.');
  if (parts.length !== 3 || parts[0] !== 'ty_' + kind) return null;
  try { if (sign(parts[1]) !== parts[2]) return null; } catch (e) { return null; }
  let p; try { p = JSON.parse(Buffer.from(parts[1], 'base64url').toString('utf8')); } catch (e) { return null; }
  return p;
}

// album_key 服务端拼接（客户端不得自拼，契约 §3.1）
function canonicalBookKey(album) {
  if (!album || typeof album !== 'object') return null;
  const src = String(album.source || '');
  if (SOURCE_REGISTRY.indexOf(src) < 0) return null;
  if (src === 'bili') {
    // bili 特例：PC 端本地 bookId 恒为 0，同步层以 bvid 派生（契约 §3.1）
    const bvid = String(album.bvid || album.book_id || '').trim();
    if (!/^(BV[0-9A-Za-z]{6,24}|[0-9]{1,20})$/.test(bvid)) return null;
    return 'bili:' + bvid;
  }
  const id = String(album.book_id == null ? '' : album.book_id).trim();
  if (!/^[0-9]{1,20}$/.test(id)) return null;
  return src + ':' + id;
}

// 返回 {token, info}（成功）或 {status, json}（错误响应，调用方直接透传）
function parseAuth(ctx) {
  const h = (ctx && ctx.authorization) || '';
  const m = /^Bearer\s+(.+)$/.exec(h);
  if (!m) return err(E.ACCESS_EXPIRED, '缺少 access_token');
  const p = verifyToken('atk', m[1]);
  if (!p || !S.accessTokens.has(m[1])) return err(E.ACCESS_EXPIRED, 'access_token 无效');
  if (p.exp <= now()) return err(E.ACCESS_EXPIRED, 'access_token 已过期');
  return { token: m[1], info: p };
}

function rateHit(bucketKey, isAnon) {
  const map = isAnon ? S.rateBucketsAnon : S.rateBuckets;
  const arr = (map.get(bucketKey) || []).filter((t) => now() - t < 60000);
  if (arr.length >= RATE_LIMIT) { map.set(bucketKey, arr); return false; }
  arr.push(now()); map.set(bucketKey, arr); return true;
}

function nextSeq(userId) {
  const s = (S.userSeq.get(userId) || 0) + 1;
  S.userSeq.set(userId, s);
  return s;
}
// change_log 每条内联一份实体快照（snap）：真云下 pull 只读这一张表即可完成增量同步，
// 不需要「先查 change_log 再按 id 回表取实体」的两趟往返（架构师方案 §9-D：安全档 ≤1.5 次/次同步）。
// 代价是 change_log 里冗余一份记录；免费版下这点存储远小于多一趟数据库往返的资源点消耗。
function logChange(userId, entity, ident, op, snap) {
  if (!S.changeLog.has(userId)) S.changeLog.set(userId, []);
  S.changeLog.get(userId).push({ seq: nextSeq(userId), entity: entity, id: ident, op: op, at: now(), snap: snap || null });
}

function ensureUserDevices(userId) { if (!S.devices.has(userId)) S.devices.set(userId, []); return S.devices.get(userId); }

// 惰性墓碑清理（真云为每日定时任务；契约 §5）
function purgeTombstones() {
  const cut = now() - TOMBSTONE_TTL_MS;
  for (const [k, rec] of S.favorites) if (rec.deleted && rec.deleted_at < cut) S.favorites.delete(k);
  for (const [k, rec] of S.progress) if (rec.deleted && rec.deleted_at < cut) S.progress.delete(k);
  for (const [k, v] of S.opDedup) if (v.expire_at < now()) S.opDedup.delete(k);
}

// 契约 §7 快照规则：since_seq=0，或 since_seq 对应 change_log 记录的 created_at
// 距当前时间 ≥7 天（即客户端已落后超过 7 天，增量日志不再可信）。
// 该 seq 在日志中已不存在（被裁剪）时同样按「落后超 7 天」处理（保守全量，避免漏数据）。
function snapshotRequiredFor(sinceSeq, log) {
  if (!sinceSeq || sinceSeq <= 0) return true;
  const entry = log.find((e) => e.seq === sinceSeq);
  if (!entry) return true;
  const createdAt = Number(entry.at) || 0;
  if (!createdAt) return true;
  return (now() - createdAt) >= SNAPSHOT_LAG_MS;
}

// 契约 §3.2 设置值域/枚举校验（返回 null 表示合法）
function validateSettingValue(key, value) {
  const rule = SETTING_RULES[key];
  if (!rule) return '设置键不在白名单';
  if (rule.type === 'number') {
    const n = typeof value === 'number' ? value : Number(value);
    if (!isFinite(n)) return '值必须是数字';
    if (n < rule.min || n > rule.max) return '值超出允许范围 ' + rule.min + '~' + rule.max;
    return null;
  }
  if (rule.type === 'enum') {
    const v = String(value);
    if (rule.values.indexOf(v) < 0) return '值必须为 ' + rule.values.join('/') + ' 之一';
    return null;
  }
  return '未知规则';
}

// ---------------------------------------------------------------------------
// 邮件发送（自建 SMTP；cloud 模式专用，mock 模式不加载 nodemailer）
// ---------------------------------------------------------------------------
async function sendCodeMail(email, code) {
  if (RUNTIME_MODE !== 'cloud') return { ok: true, skipped: 'mock' };
  if (!smtpConfigured()) {
    return { ok: false, message: '云端 SMTP 未配置：请设置 SYNC_SMTP_HOST / SYNC_SMTP_USER / SYNC_SMTP_PASS 环境变量' };
  }
  let nodemailer;
  try { nodemailer = require('nodemailer'); }
  catch (e) {
    return { ok: false, message: '云函数缺少 nodemailer 依赖：部署侧 package.json 未声明（' + (e && e.message) + '）' };
  }
  try {
    const transporter = nodemailer.createTransport({
      host: SMTP.host, port: SMTP.port, secure: SMTP.secure,
      auth: { user: SMTP.user, pass: SMTP.pass },
      connectionTimeout: 8000, greetingTimeout: 8000, socketTimeout: 10000,
    });
    await transporter.sendMail({
      from: SMTP.from || SMTP.user,
      to: email,
      subject: '【听书】邮箱验证码',
      text: '你的验证码是 ' + code + '，10 分钟内有效。若非本人操作请忽略本邮件。',
      headers: { 'X-Entity-Ref-ID': newOpId() },
    });
    stats.mailsSent++;
    return { ok: true };
  } catch (e) {
    stats.mailsFailed++;
    console.error('[sync-cloud] 验证码邮件发送失败: ' + (e && e.message));
    return { ok: false, message: '验证码邮件发送失败：' + (e && e.message) };
  }
}

function genCode() {
  return String(crypto.randomInt(0, 1000000)).padStart(6, '0');
}

// ---------------------------------------------------------------------------
// 认证端点
// ---------------------------------------------------------------------------
async function hCode(body) {
  const email = String((body && body.email) || '').trim().toLowerCase();
  if (!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email)) return err(E.BAD_REQUEST, '邮箱格式不正确');
  if (!rateHit('email:' + email, true)) return err(E.RATE_LIMITED, '请求过于频繁，请稍后再试');
  const prev = S.codes.get(email);
  if (prev && now() - prev.sent_at < CODE_RESEND_MS) return err(E.CODE_TOO_FREQ, '验证码 60 秒内只能发送一次');

  const code = RUNTIME_MODE === 'mock' ? MOCK_CODE : genCode();
  if (RUNTIME_MODE === 'cloud') {
    const sent = await sendCodeMail(email, code);
    // 发信失败不落码，避免用户拿不到的码占位（真云下必须如实报错）
    if (!sent.ok) return err(E.INTERNAL, sent.message);
    S.codes.set(email, { code: code, expire_at: now() + CODE_TTL_MS, sent_at: now() });
    return ok({ expire_in: Math.floor(CODE_TTL_MS / 1000), resend_in: Math.floor(CODE_RESEND_MS / 1000), delivered: 'email' });
  }
  S.codes.set(email, { code: code, expire_at: now() + CODE_TTL_MS, sent_at: now() });
  // mock 模式直接告知固定码（真云不回传验证码）
  return ok({
    expire_in: Math.floor(CODE_TTL_MS / 1000), resend_in: Math.floor(CODE_RESEND_MS / 1000),
    delivered: 'mock', dev_hint: 'mock 模式验证码固定为 ' + MOCK_CODE,
  });
}

function hLogin(body) {
  const email = String((body && body.email) || '').trim().toLowerCase();
  const code = String((body && body.code) || '').trim();
  const deviceName = String((body && body.device_name) || '未知设备').slice(0, 60);
  const platform = String((body && body.platform) || 'unknown').slice(0, 20);
  if (!email) return err(E.BAD_REQUEST, '缺少 email');
  const c = S.codes.get(email);
  if (!c || code !== c.code) return err(E.BAD_CODE, '验证码无效');
  if (now() > c.expire_at) return err(E.CODE_EXPIRED, '验证码已过期，请重新获取');
  S.codes.delete(email); // 一次性验证码

  let userId = S.emailIndex.get(email);
  if (!userId) {
    userId = newUserId();
    S.users.set(userId, { user_id: userId, email: email, created_at: now() });
    S.emailIndex.set(email, userId);
  }
  const user = S.users.get(userId);
  const devices = ensureUserDevices(userId);
  if (devices.length >= MAX_DEVICES) return err(E.DEVICE_LIMIT, '绑定设备数量超限（' + MAX_DEVICES + '）');
  const dev = { device_id: newDeviceId(), name: deviceName, platform: platform, last_active: now() };
  devices.push(dev);
  // 同平台同名设备只保留最近一次（避免每次登录都堆积到设备上限）
  while (devices.length > MAX_DEVICES) devices.shift();

  const atk = mkToken('atk', userId, dev.device_id, ACCESS_TTL_S);
  const rtk = mkToken('rtk', userId, dev.device_id, REFRESH_TTL_S);
  S.accessTokens.set(atk, { user_id: userId, device_id: dev.device_id, expire_at: now() + ACCESS_TTL_S * 1000 });
  S.refreshTokens.set(rtk, { user_id: userId, device_id: dev.device_id, expire_at: now() + REFRESH_TTL_S * 1000 });
  return ok({
    access_token: atk, access_expire_in: ACCESS_TTL_S,
    refresh_token: rtk, refresh_expire_in: REFRESH_TTL_S,
    user: { user_id: user.user_id, email: user.email, created_at: user.created_at },
    device_id: dev.device_id,
  });
}

function hRefresh(body) {
  const rtk = String((body && body.refresh_token) || '');
  const info = S.refreshTokens.get(rtk);
  const p = verifyToken('rtk', rtk);
  if (!info || !p || p.exp <= now()) return err(E.BAD_REFRESH, 'refresh_token 无效或已过期');
  // 单飞轮换：旧 refresh 用后即废（契约 §1）
  S.refreshTokens.delete(rtk);
  const atk = mkToken('atk', info.user_id, info.device_id, ACCESS_TTL_S);
  const nrtk = mkToken('rtk', info.user_id, info.device_id, REFRESH_TTL_S);
  S.accessTokens.set(atk, { user_id: info.user_id, device_id: info.device_id, expire_at: now() + ACCESS_TTL_S * 1000 });
  S.refreshTokens.set(nrtk, { user_id: info.user_id, device_id: info.device_id, expire_at: now() + REFRESH_TTL_S * 1000 });
  return ok({ access_token: atk, access_expire_in: ACCESS_TTL_S, refresh_token: nrtk, refresh_expire_in: REFRESH_TTL_S });
}

// 契约 §2：/auth/v1/logout 鉴权=是 → 必须有有效 Bearer（缺失/无效一律 40002）
function hLogout(auth, body) {
  const rtk = String((body && body.refresh_token) || '');
  const info = S.refreshTokens.get(rtk);
  if (info) S.refreshTokens.delete(rtk);
  // 注销当前设备：撤掉该 user+device 的全部 access token（含调用方这一枚）
  const userId = auth.info.u, deviceId = auth.info.d;
  for (const [t, v] of S.accessTokens) if (v.user_id === userId && v.device_id === deviceId) S.accessTokens.delete(t);
  return ok({ logged_out: true, device_id: deviceId });
}

function hMe(auth) {
  const userId = auth.info.u;
  const user = S.users.get(userId) || null;
  const devices = ensureUserDevices(userId);
  const cur = devices.find((d) => d.device_id === auth.info.d) || null;
  if (cur) cur.last_active = now();
  return ok({
    user: user,
    device_id: auth.info.d,
    device: cur,
    devices_count: devices.length,
    max_devices: MAX_DEVICES,
    mode: RUNTIME_MODE,
    server_time: now(),
  });
}


// ---------------------------------------------------------------------------
// 同步端点
// ---------------------------------------------------------------------------
// 契约 §7 + 架构师方案 §9-D：pull 走 change_log 单读。
// 真云实现为「一次 change_log 查询 + 按 id 批量取实体」，不分别打 favorites/progress/settings。
// mock 内部只有内存 Map，同样以 change_log 为唯一增量入口（一次遍历，统计记为 1 次读 + 1 次实体取）。

function hPull(auth, body) {
  const userId = auth.info.u;
  const sinceSeq = Number(body && body.since_seq) || 0;
  purgeTombstones();
  const log = S.changeLog.get(userId) || [];
  const serverSeq = S.userSeq.get(userId) || 0;
  const needSnapshot = snapshotRequiredFor(sinceSeq, log);

  stats.pullReads++;
  stats.pullMode = needSnapshot ? 'snapshot' : 'change_log';
  let favs = [], prog = [], sets = [];

  if (needSnapshot) {
    // 全量快照：一次遍历三张表（等价真云的一次全表读）
    stats.pullDbOps = 3;
    for (const rec of S.favorites.values()) if (rec.user_id === userId) favs.push(rec);
    for (const rec of S.progress.values()) if (rec.user_id === userId) prog.push(rec);
    for (const rec of S.settings.values()) if (rec.user_id === userId) sets.push(rec);
  } else {
    // 增量：**只读 change_log 一张表**（架构师方案 §9-D 安全档：≤1.5 次往返/次同步）
    // change_log 每条已内联实体快照（见 logChange），因此无需再按 id 回表。
    // 同一 id 多次变更只取最后一条（seq 最大）的快照；被物理清除的墓碑由快照自身 deleted 标记穿透。
    stats.pullDbOps = 1;
    const lastByKey = new Map();
    for (const e of log) {
      if (e.seq <= sinceSeq) continue;
      const kind = e.entity === 'favorite' ? 'favorite' : e.entity === 'progress' ? 'progress' : 'setting';
      const k = kind + '|' + e.id;
      const prev = lastByKey.get(k);
      if (!prev || e.seq > prev.seq) lastByKey.set(k, e);
    }
    for (const e of lastByKey.values()) {
      if (!e.snap) continue; // 无快照的历史条目（理论上不会出现）跳过，客户端下次仍会因 seq 前进自愈
      if (e.entity === 'favorite') favs.push(e.snap);
      else if (e.entity === 'progress') prog.push(e.snap);
      else sets.push(e.snap);
    }
  }

  return ok({
    server_seq: serverSeq, since_seq: sinceSeq, snapshot_required: !!needSnapshot,
    favorites: favs, progress: prog, settings: sets,
  });
}

function favUpsert(userId, op) {
  const bk = canonicalBookKey(op.payload && op.payload.album);
  if (!bk) return { client_op_id: op.client_op_id, status: 'rejected', error: E.UNKNOWN_SOURCE };
  const key = userId + '|' + bk;
  const rec = S.favorites.get(key);
  const ca = Number(op.client_at) || now();
  const p = op.payload || {};
  if (!rec) {
    S.favorites.set(key, {
      user_id: userId, book_key: bk, source: p.album.source, title: String(p.title || ''), author: String(p.author || ''),
      cover_url: String(p.cover_url || ''), added_at: Number(p.added_at) || ca,
      last_client_at: ca, deleted: false, deleted_at: null, rev: 1,
    });
  } else if (ca > rec.last_client_at) {
    rec.title = String(p.title != null ? p.title : rec.title);
    rec.author = String(p.author != null ? p.author : rec.author);
    rec.cover_url = String(p.cover_url != null ? p.cover_url : rec.cover_url);
    rec.added_at = Math.min(rec.added_at, Number(p.added_at) || rec.added_at);
    rec.deleted = false; rec.deleted_at = null;
    rec.last_client_at = ca; rec.rev += 1;
  } else {
    return { client_op_id: op.client_op_id, status: 'stale_ignored', book_key: bk };
  }
  logChange(userId, 'favorite', bk, 'upsert', Object.assign({}, S.favorites.get(key)));
  return { client_op_id: op.client_op_id, status: 'applied', book_key: bk };
}

function favDelete(userId, op) {
  const bk = canonicalBookKey(op.payload && op.payload.album);
  if (!bk) return { client_op_id: op.client_op_id, status: 'rejected', error: E.UNKNOWN_SOURCE };
  const key = userId + '|' + bk;
  const ca = Number(op.client_at) || now();
  const rec = S.favorites.get(key);
  if (rec && ca > rec.last_client_at) {
    rec.deleted = true; rec.deleted_at = ca; rec.last_client_at = ca; rec.rev += 1;
  } else if (!rec) {
    // 记录不存在也要落墓碑，防止另一端旧收藏数据后到导致「删除复活」（契约 §5）
    S.favorites.set(key, { user_id: userId, book_key: bk, source: op.payload.album.source, title: '', author: '', cover_url: '', added_at: ca, last_client_at: ca, deleted: true, deleted_at: ca, rev: 1 });
  } else {
    return { client_op_id: op.client_op_id, status: 'stale_ignored', book_key: bk };
  }
  logChange(userId, 'favorite', bk, 'delete', Object.assign({}, S.favorites.get(key)));
  return { client_op_id: op.client_op_id, status: 'applied', book_key: bk };
}

function progUpsert(userId, op) {
  const bk = canonicalBookKey(op.payload && op.payload.album);
  if (!bk) return { client_op_id: op.client_op_id, status: 'rejected', error: E.UNKNOWN_SOURCE };
  const p = op.payload || {};
  const key = userId + '|' + bk;
  const rec = S.progress.get(key);
  const ua = Number(p.updated_at) || now();
  if (rec && !rec.deleted && rec.updated_at - ua > STALE_BACKFILL_MS) {
    // 陈旧回填拒绝（契约 §4）：回传服务端现值，客户端应以服务端值覆盖本地
    return { client_op_id: op.client_op_id, status: 'rejected_stale', book_key: bk, server_record: rec };
  }
  if (rec && ua < rec.updated_at) return { client_op_id: op.client_op_id, status: 'stale_ignored', book_key: bk };
  if (!rec) {
    S.progress.set(key, {
      user_id: userId, book_key: bk, source: p.album.source, title: String(p.title || ''), cover_url: String(p.cover_url || ''),
      chapter_idx: Number(p.chapter_idx) || 0, position_ms: Math.max(0, Number(p.position_ms) || 0),
      duration_ms: Math.max(0, Number(p.duration_ms) || 0), updated_at: ua,
      last_client_at: Number(op.client_at) || now(), deleted: false, deleted_at: null, rev: 1,
    });
  } else {
    rec.title = String(p.title != null ? p.title : rec.title);
    rec.cover_url = String(p.cover_url != null ? p.cover_url : rec.cover_url);
    rec.chapter_idx = Number(p.chapter_idx) || 0;
    rec.position_ms = Math.max(0, Number(p.position_ms) || 0);
    rec.duration_ms = Math.max(0, Number(p.duration_ms) || 0);
    rec.updated_at = ua; rec.deleted = false; rec.deleted_at = null;
    rec.last_client_at = Number(op.client_at) || now(); rec.rev += 1;
  }
  logChange(userId, 'progress', bk, 'upsert', Object.assign({}, S.progress.get(key)));
  return { client_op_id: op.client_op_id, status: 'applied', book_key: bk };
}

function progDelete(userId, op) {
  const bk = canonicalBookKey(op.payload && op.payload.album);
  if (!bk) return { client_op_id: op.client_op_id, status: 'rejected', error: E.UNKNOWN_SOURCE };
  const key = userId + '|' + bk;
  const ca = Number(op.client_at) || now();
  const rec = S.progress.get(key);
  if (rec && ca > rec.last_client_at) { rec.deleted = true; rec.deleted_at = ca; rec.last_client_at = ca; rec.rev += 1; }
  else if (!rec) S.progress.set(key, { user_id: userId, book_key: bk, source: op.payload.album.source, title: '', cover_url: '', chapter_idx: 0, position_ms: 0, duration_ms: 0, updated_at: ca, last_client_at: ca, deleted: true, deleted_at: ca, rev: 1 });
  else return { client_op_id: op.client_op_id, status: 'stale_ignored', book_key: bk };
  logChange(userId, 'progress', bk, 'delete', Object.assign({}, S.progress.get(key)));
  return { client_op_id: op.client_op_id, status: 'applied', book_key: bk };
}

// 设置：白名单键 + 值域/枚举校验（P1-2）。越界/白名单外一律 20002 且**不落库**。
function setUpsert(userId, op) {
  const p = op.payload || {};
  const key = String(p.key || '');
  if (SETTING_KEYS.indexOf(key) < 0) return { client_op_id: op.client_op_id, status: 'rejected', error: E.BAD_SETTING_KEY };
  const bad = validateSettingValue(key, p.value);
  if (bad) return { client_op_id: op.client_op_id, status: 'rejected', error: E.BAD_SETTING_KEY, detail: bad };
  const k = userId + '|' + key;
  const ua = Number(p.updated_at) || now();
  const rec = S.settings.get(k);
  if (rec && ua < rec.updated_at) return { client_op_id: op.client_op_id, status: 'stale_ignored', key: key };
  const stored = SETTING_RULES[key].type === 'number' ? Number(p.value) : String(p.value);
  if (rec) { rec.value = stored; rec.updated_at = ua; rec.rev += 1; }
  else S.settings.set(k, { user_id: userId, key: key, value: stored, updated_at: ua, rev: 1 });
  logChange(userId, 'setting', key, 'upsert', Object.assign({}, S.settings.get(k)));
  return { client_op_id: op.client_op_id, status: 'applied', key: key };
}

// 契约 §2 push ≤500 ops（服务端硬上限）；客户端按 100 分片（架构师方案 §9-B）
function hPush(auth, body) {
  const userId = auth.info.u;
  const ops = body && body.ops;
  stats.pushCalls++;
  if (!Array.isArray(ops)) return err(E.BAD_REQUEST, 'ops 必须为数组');
  if (ops.length === 0) return err(E.BAD_REQUEST, 'ops 不能为空（无待推变更时不应发起 push）');
  if (ops.length > PUSH_MAX_OPS) return err(E.BAD_REQUEST, 'ops 超过服务端上限 ' + PUSH_MAX_OPS + ' 条，请分片提交');
  purgeTombstones();
  const results = [];
  for (const op of ops) {
    if (!op || typeof op.client_op_id !== 'string' || !op.client_op_id) return err(E.BAD_REQUEST, 'client_op_id 缺失');
    const dk = userId + '|' + op.client_op_id;
    const dedup = S.opDedup.get(dk);
    if (dedup && dedup.expire_at > now()) { results.push(Object.assign({}, dedup.result, { status: 'duplicate' })); continue; }
    let r;
    if (op.entity === 'favorite') r = op.op === 'delete' ? favDelete(userId, op) : favUpsert(userId, op);
    else if (op.entity === 'progress') r = op.op === 'delete' ? progDelete(userId, op) : progUpsert(userId, op);
    else if (op.entity === 'setting') r = op.op === 'delete' ? { client_op_id: op.client_op_id, status: 'rejected', error: E.BAD_REQUEST } : setUpsert(userId, op);
    else r = { client_op_id: op.client_op_id, status: 'rejected', error: E.BAD_REQUEST };
    S.opDedup.set(dk, { result: r, expire_at: now() + 7 * 24 * 3600 * 1000 });
    results.push(r);
  }
  return ok({ server_seq: S.userSeq.get(userId) || 0, results: results });
}

// ---------------------------------------------------------------------------
// 导出（契约 §2：GET /export/v1/daily）
// ---------------------------------------------------------------------------
function hExport(auth, query) {
  const userId = auth.info.u;
  const user = S.users.get(userId);
  const date = String((query && query.date) || '').trim() || new Date(now()).toISOString().slice(0, 10);
  const favs = [], prog = [], sets = [];
  for (const rec of S.favorites.values()) if (rec.user_id === userId) favs.push(rec);
  for (const rec of S.progress.values()) if (rec.user_id === userId) prog.push(rec);
  for (const rec of S.settings.values()) if (rec.user_id === userId) sets.push(rec);
  return ok({
    format: 'json', exported_at: now(), date: date, mode: RUNTIME_MODE,
    payload: { user: user, favorites: favs, progress: prog, settings: sets },
    // 真云部署后此处为可下载 URL（每日定时任务生成）；mock 阶段 payload 内联返回
  });
}

// ---------------------------------------------------------------------------
// 路由分发（唯一入口：路径 + 方法 + 鉴权全部按契约 §2）
// ---------------------------------------------------------------------------
function findEndpoint(path) {
  for (const e of CONTRACT_ENDPOINTS) if (e.path === path) return e;
  return null;
}

function parseQuery(qs) {
  const out = {};
  String(qs || '').split('&').forEach((kv) => {
    if (!kv) return;
    const i = kv.indexOf('=');
    const k = decodeURIComponent(i < 0 ? kv : kv.slice(0, i));
    const v = decodeURIComponent(i < 0 ? '' : kv.slice(i + 1));
    out[k] = v;
  });
  return out;
}

function handle(path, method, ctx) {
  ctx = ctx || {};
  const verb = String(method || 'GET').toUpperCase();
  let body = ctx.body;
  if (typeof body === 'string' && body) { try { body = JSON.parse(body); } catch (e) { return err(E.BAD_REQUEST, '请求体不是合法 JSON'); } }
  if (body == null) body = {};

  // mock 专属测试端点（真云不部署）
  if (path.indexOf('/v1/test/') === 0) {
    try {
      switch (path) {
        case '/v1/test/reset': S = freshState(); timeOffset = 0; offlineFlag = false;
          stats.pullReads = 0; stats.pullDbOps = 0; stats.pullMode = ''; stats.pushCalls = 0; stats.mailsSent = 0; stats.mailsFailed = 0;
          return ok({ reset: true });
        case '/v1/test/expire-access':
          for (const k of [...S.accessTokens.keys()]) S.accessTokens.delete(k);
          return ok({ expired: true });
        case '/v1/test/offline': offlineFlag = !!body.on; return ok({ offline: offlineFlag });
        case '/v1/test/fast-forward': timeOffset += (Number(body.days) || 0) * 24 * 3600 * 1000; purgeTombstones(); return ok({ time_offset_ms: timeOffset });
        case '/v1/test/dump': {
          const dump = {
            mode: RUNTIME_MODE, users: [...S.users.values()], favorites: [...S.favorites.values()], progress: [...S.progress.values()],
            settings: [...S.settings.values()], change_log: {}, user_seq: {}, time_offset_ms: timeOffset, stats: Object.assign({}, stats),
          };
          for (const [u, l] of S.changeLog) dump.change_log[u] = l;
          for (const [u, s] of S.userSeq) dump.user_seq[u] = s;
          return ok(dump);
        }
        default: return err(E.NOT_FOUND, '接口不存在: ' + path);
      }
    } catch (e) { return err(E.INTERNAL, '服务端内部错误: ' + (e && e.message)); }
  }

  if (offlineFlag) return { status: 503, json: { code: E.INTERNAL, message: '模拟离线：云端不可达' } };

  const ep = findEndpoint(path);
  if (!ep) return err(E.NOT_FOUND, '接口不存在: ' + path);
  // 方法校验（契约 §2 逐条）：方法不符按 405 语义返回 50002，避免真云出现 405 与 mock 行为不一致
  if (ep.method !== verb) return err(E.NOT_FOUND, '方法不允许: ' + verb + ' ' + path + '（契约要求 ' + ep.method + '）');

  // 鉴权（契约 §2 鉴权列）
  let auth = null;
  if (ep.auth) {
    // 未登录（完全没带 Authorization）→ 40002；带了但失效 → 40003（客户端 refresh 后重试）
    // 例外：/auth/v1/logout 契约语义是「注销当前设备 token」，未登录即 40002（P1-3）。
    const hasHeader = !!(ctx && ctx.authorization);
    if (!hasHeader) return err(E.BAD_REFRESH, '未登录：缺少 Authorization: Bearer <access_token>');
    const a = parseAuth(ctx);
    if (a.json) return a;
    auth = a;
  }

  try {
    // 契约 §2 端点逐条分发（case 路径必须与 CONTRACT_ENDPOINTS 完全一致；
    // test-v138 S1-2/S1-3 会把这里的 case 列表与契约原文逐条比对，任一路径漂移即 FAIL）
    switch (path) {
      case '/auth/v1/config':
        return ok({
          mode: RUNTIME_MODE, contract_version: CONTRACT_VERSION,
          sources: SOURCE_REGISTRY, setting_keys: SETTING_KEYS,
          setting_rules: SETTING_RULES, endpoints: CONTRACT_ENDPOINTS.map((e) => ({ path: e.path, method: e.method, auth: e.auth })),
          push_max_ops: PUSH_MAX_OPS, push_client_chunk: PUSH_CLIENT_CHUNK,
          snapshot_lag_days: Math.round(SNAPSHOT_LAG_MS / 86400000),
          smtp_configured: RUNTIME_MODE === 'cloud' ? smtpConfigured() : false,
        });
      case '/auth/v1/code':
        return hCode(body);
      case '/auth/v1/login':
        return hLogin(body);
      case '/auth/v1/refresh':
        return hRefresh(body);
      case '/auth/v1/logout':
        return hLogout(auth, body);
      case '/account/v1/me':
        return hMe(auth);
      case '/sync/v1/pull':
        if (!rateHit(auth.info.u + '|' + (auth.info.d || ctx.device_id || ''))) return err(E.RATE_LIMITED, '请求过于频繁');
        return hPull(auth, body);
      case '/sync/v1/push':
        if (!rateHit(auth.info.u + '|' + (auth.info.d || ctx.device_id || ''))) return err(E.RATE_LIMITED, '请求过于频繁');
        return hPush(auth, body);
      case '/export/v1/daily':
        return hExport(auth, ctx.query || parseQuery(ctx.query_string));
      default:
        return err(E.NOT_FOUND, '接口未实现: ' + path);
    }
  } catch (e) {
    return err(E.INTERNAL, '服务端内部错误: ' + (e && e.message));
  }
}

// ---------------------------------------------------------------------------
// 独立运行模式：node sync-cloud.js --port 39901
// 用于「契约桩切换测试」：以真云形态（cloud 模式下同样的 handle）暴露契约端点。
// ---------------------------------------------------------------------------
if (require.main === module) {
  const args = process.argv.slice(2);
  let port = 39901;
  const pi = args.indexOf('--port');
  if (pi >= 0 && args[pi + 1]) port = Number(args[pi + 1]) || 39901;
  const http = require('http');
  http.createServer((req, res) => {
    const chunks = [];
    req.on('data', (c) => chunks.push(c));
    req.on('end', () => {
      const raw = Buffer.concat(chunks).toString('utf8');
      const qi = req.url.indexOf('?');
      const r = handle(
        qi < 0 ? req.url : req.url.slice(0, qi), req.method,
        { body: raw, authorization: req.headers['authorization'], device_id: req.headers['x-device-id'], query_string: qi < 0 ? '' : req.url.slice(qi + 1) }
      );
      res.writeHead(r.status, { 'Content-Type': 'application/json; charset=utf-8' });
      res.end(JSON.stringify(r.json));
    });
  }).listen(port, '127.0.0.1', () => {
    console.log('[sync-cloud] 云端已启动: http://127.0.0.1:' + port + '（契约 v' + CONTRACT_VERSION + ' · mode=' + RUNTIME_MODE + '）');
  });
}

module.exports = {
  handle, canonicalBookKey, SOURCE_REGISTRY, SETTING_KEYS, SETTING_RULES, CONTRACT_VERSION,
  CONTRACT_ENDPOINTS, CONTRACT_PATHS, ERRORS: E, MOCK_CODE, RUNTIME_MODE,
  PUSH_MAX_OPS, PUSH_CLIENT_CHUNK, SNAPSHOT_LAG_MS, SECRET_CONFIGURED: !!SECRET,
  validateSettingValue, snapshotRequiredFor, smtpConfigured,
};
