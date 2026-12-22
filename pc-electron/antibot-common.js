// v1.1.5 反爬验证共享纯逻辑（无 Electron 依赖）——可在纯 Node 下单测。
// v1.1.7-fix P2：本模块当前产品层无 require 引用（server.js / main.js 均未引入），
//   保留理由是 test-v117 / test-v125 / test-v130 用它做页面分类器、凭证构建与状态机的
//   单元测试，删除会打断回归基线；且它是去站点化的通用纯逻辑，未来接入
//   「滑块闸门 + Cloudflare 双层验证」类站点可直接复用。
//   页面分类、双凭证构建与验证状态机均不绑定具体站点，也不绑定任何音源键。
//
// 以下特征取自某站闸门页真实样本（离线取证，样本仅用于说明判定要素）：
//   1. 搜索闸门页（?s= 首次访问）title 含「搜索驗證|搜索验证」，含 class="be-search-captcha-box"
//      滑块盒；该响应同时 set-cookie: be_captcha_token（未验证态）。
//   2. 用户拖动滑块 → be_ajax_verify（admin-ajax.php）→ 服务端把该 token 标记为已验证
//      → location.reload() → 页面变为真实内容（token 值本身不变）。
//   3. 已验证的 be_captcha_token 单独即可让无 Cookie 的 Node https 请求过闸（复放实验证实）；
//      cf_clearance 单独不行，但真机上 Cloudflare 层可能另要求它，故一并提取/注入。
//
// 判定原则：**以页面内容分类为完成信号，不以 cookie 出现为完成信号**；
// 失败/超时/关闭三条路径统一由状态机结算，不挂起任何等待者。

'use strict';

// 验证兜底超时（5 分钟），与产品验收口径一致
const ANTIBOT_TIMEOUT_MS = 300000;

// URL 形态标题（网络错误页常把 URL 当 title）——不算真实内容页
function titleLooksLikeUrl(t) {
  return /^https?:\/\//i.test(t) || /^[\w-]+(\.[\w-]+)+(\/\S*)?$/i.test(t);
}

// ===================== 1) 页面状态分类器 =====================
// 输入：页面 title、是否含搜索闸门盒（.be-search-captcha-box / .search-slider-box）、
//       是否含 Cloudflare 挑战特征（Turnstile iframe / 「请稍候」标题 等）。
// 输出：'gate'（站点滑块闸门）| 'cf'（Cloudflare 挑战页）| 'passed'（已过闸的真实页面）| 'unknown'。
// 注意：详情页评论区的 bec-slidercaptcha 不是闸门，不得据此判 gate；
//       真实内容页的判定是「非闸门、非挑战、title 是正常文案（非 URL/空）」。
function classifyAntibotPage(title, hasGateBox, cfLike) {
  const t = String(title || '');
  if (hasGateBox) return 'gate';
  if (/搜索驗證|搜索验证/.test(t)) return 'gate';
  if (cfLike || /请稍候|請稍候|Just a moment/i.test(t)) return 'cf';
  if (!t || titleLooksLikeUrl(t)) return 'unknown';
  return 'passed';
}

// ===================== 2) 凭证 → Cookie 头构建（请求层注入用） =====================
// antibot.json 按音源键存凭证，支持两种格式：
//   扁平格式：data.<src> = { be_captcha_token: '<string>', saved_at_ms, max_age_sec }
//   结构格式：data.<src> = { be_captcha_token: {value, expires_at_ms},
//                           cf_clearance: {value, expires_at_ms}, saved_at_ms }
// 返回 'be_captcha_token=..; cf_clearance=..'（只拼未过期项），无可用凭证时返回 null。
function buildMsrcCookieHeader(data, sourceKey, nowMs) {
  const now = Number.isFinite(nowMs) ? Number(nowMs) : Date.now();
  const y = data && data[sourceKey];
  if (!y || typeof y !== 'object') return null;
  const parts = [];

  const be = y.be_captcha_token;
  if (typeof be === 'string' && be) {
    // v1.1.4 扁平格式（兼容旧用户数据）
    const ttlMs = (Number(y.max_age_sec) > 0 ? Number(y.max_age_sec) : 86400) * 1000;
    if (now - (Number(y.saved_at_ms) || 0) < ttlMs) parts.push('be_captcha_token=' + be);
  } else if (be && typeof be === 'object' && be.value) {
    if (now < (Number(be.expires_at_ms) || 0)) parts.push('be_captcha_token=' + be.value);
  }

  const cf = y.cf_clearance;
  if (cf && typeof cf === 'object' && cf.value && now < (Number(cf.expires_at_ms) || 0)) {
    parts.push('cf_clearance=' + cf.value);
  }

  return parts.length ? parts.join('; ') : null;
}

// ===================== 3) 验证状态机 =====================
// driver 接口（由 main.js 注入，测试用假 driver）：
//   captureCredentials(): Promise<creds|null>  读取验证窗口 session 的 cookie
//       creds = { be_captcha_token: {value, expires_at_ms}, cf_clearance?: {value, expires_at_ms} }
//   persistCredentials(creds): void             写入 antibot.json
//   closeWindow(): void                          成功/超时后关闭验证窗口
//   setTimer(fn, ms)/clearTimer(id): 定时器注入（测试用假时钟）
//   onSettled(result): void                      结算回调（可选，main.js 清理 machine 引用）
//   log(msg): void                               日志（可选）
// 事件入口：
//   onPageState('gate'|'cf'|'unknown') —— 非通过态：继续等待（不结算）
//   onPageState('passed')              —— 过闸：提取凭证 → 持久化 → settle(ok) → 关窗
//   onClosed()                          —— 用户关窗：settle(fail)
//   onLoadError(msg)                    —— 加载失败：settle(fail)
//   超时（start() 起 timeoutMs 后）      —— settle(fail) → 关窗
// 不变量：settle 只发生一次；所有已入队等待者一次性 resolve；settle 后一切事件为 no-op。
function createAntibotMachine(driver) {
  const d = driver || {};
  const timeoutMs = (Number(d.timeoutMs) > 0) ? Number(d.timeoutMs) : ANTIBOT_TIMEOUT_MS;
  const setTimer = (typeof d.setTimer === 'function') ? d.setTimer : ((fn, ms) => setTimeout(fn, ms));
  const clearTimer = (typeof d.clearTimer === 'function') ? d.clearTimer : ((id) => clearTimeout(id));
  const log = (typeof d.log === 'function') ? d.log : (() => {});

  let waiters = [];       // [{resolve}]
  let settled = false;
  let lastResult = null;
  let timerId = null;
  let capturing = false;  // 防止 'passed' 高频触发时重复进入凭证提取

  function settle(result) {
    if (settled) return;
    settled = true;
    lastResult = result;
    if (timerId !== null && timerId !== undefined) { try { clearTimer(timerId); } catch (_) {} timerId = null; }
    const list = waiters;
    waiters = [];
    for (const w of list) {
      try { w.resolve(result); } catch (_) { /* 单个等待者异常不影响其它等待者 */ }
    }
    if (typeof d.onSettled === 'function') { try { d.onSettled(result); } catch (_) {} }
  }

  function callClose() {
    if (typeof d.closeWindow === 'function') { try { d.closeWindow(); } catch (_) {} }
  }

  const machine = {
    get settled() { return settled; },

    addWaiter(resolveFn) {
      if (typeof resolveFn !== 'function') return;
      if (settled) { try { resolveFn(lastResult); } catch (_) {} return; }
      waiters.push({ resolve: resolveFn });
    },

    start() {
      if (timerId !== null && timerId !== undefined) return;
      timerId = setTimer(() => {
        timerId = null;
        settle({ ok: false, reason: '验证超时（5 分钟）未完成，可重新发起验证' });
        callClose();
      }, timeoutMs);
    },

    onPageState(state) {
      if (settled) return;
      if (state !== 'passed') return; // gate / cf / unknown：等用户完成，不结算
      if (capturing) return;
      if (typeof d.captureCredentials !== 'function') return;
      capturing = true;
      Promise.resolve().then(d.captureCredentials).then((creds) => {
        capturing = false;
        if (settled) return;
        if (!creds || !creds.be_captcha_token || !creds.be_captcha_token.value) {
          log('页面已判定过闸，但未取到 be_captcha_token，继续等待（超时兜底）');
          return;
        }
        if (typeof d.persistCredentials === 'function') {
          try { d.persistCredentials(creds); } catch (e) { log('凭证持久化失败: ' + (e && e.message)); }
        }
        log('凭证已提取并持久化（be_captcha_token' + (creds.cf_clearance ? ' + cf_clearance' : '') + '）');
        settle({
          ok: true,
          token: creds.be_captcha_token.value,
          cf_clearance: creds.cf_clearance ? creds.cf_clearance.value : null,
        });
        callClose();
      }).catch((e) => {
        capturing = false;
        log('凭证提取异常: ' + (e && e.message));
      });
    },

    onClosed() {
      settle({ ok: false, reason: '验证窗口已关闭，未完成验证' });
    },

    onLoadError(msg) {
      settle({ ok: false, reason: '加载失败: ' + (msg || '未知错误') });
    },

    // 主窗口退出等场景：明确中止，避免等待者挂起
    dispose() {
      settle({ ok: false, reason: '验证流程已中止' });
    },
  };

  return machine;
}

module.exports = {
  ANTIBOT_TIMEOUT_MS,
  classifyAntibotPage,
  buildMsrcCookieHeader,
  createAntibotMachine,
};
