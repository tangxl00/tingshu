// proxy-common.js —— v1.1.11 返修第 2 轮：系统代理支持（Windows / macOS / Linux）+ CONNECT 隧道
//
// 背景（用户真机反馈 → 已闭环的根因）：「听友FM 的音源链接超时」。
//   站点本身在线，其余音源正常；用户电脑挂着代理软件，代理软件按规则拦截了本程序的直连出站，
//   而 Node 的服务端请求**从不读系统代理设置** → 只有命中拦截规则的 tingyou.fm / file.hgeuz.cn
//   表现为「连接超时」。v1.1.11 及以前只在错误文案里写「请开全局/TUN 模式」。
//
// 本模块职责（单一事实源，供 server.js 与测试共用）：
//   1) 探测系统代理：环境变量 → Windows 注册表 → mac/linux 系统设置 → PAC（显式配置才启用）
//   2) 用 HTTP CONNECT 隧道为 https 上游提供 agent（Node 原生 agent 做不到）
//   3) 提供 proxyForHost / applyProxyOptions 供 upstreamOptions 统一注入
//
// ============================ v1.1.11 第 2 轮返修（质检 P0/P1/P2）============================
// P0 PAC 求值沙箱逃逸（可执行任意代码）——原实现用 vm.createContext(宿主对象) 求值远程 PAC
//    脚本，脚本里 this.constructor.constructor('return process')() 能翻回宿主 realm 拿到真
//    process。本文件实测确认：vm 的 codeGeneration:{strings:false} **挡不住**这条链，因为
//    sandbox 是宿主对象，其 constructor 就是宿主 Object → 宿主 Function。修复采用三层叠加：
//      ① 去掉默认明文 wpad 自动探测（原 PAC_DEFAULT_URL='http://wpad/wpad.dat'）。现在
//         **只有显式配置**（注册表 AutoConfigURL / 环境变量 TINGYOU_PAC_URL）才会去拉 PAC，
//         且非 https 的地址会在诊断里标注明文风险；
//      ② 求值移入**一次性子进程**（child_process.spawn 一个临时 worker 脚本，硬超时 kill，
//         只回传一个字符串），主进程永不执行 PAC 脚本代码；
//      ③ worker 内再用 null 原型上下文 + codeGeneration:{strings:false,wasm:false} 求值
//         （实测只有 null 原型才能让 this.constructor / globalThis.constructor 变 undefined），
//         并对回传结果做白名单校验（只接受 DIRECT / PROXY host:port 语法）。
//    之所以不只做 ③：Node 官方明确 vm 不是安全边界，必须叠加进程隔离。
// P1-1 开关关闭仍拉取并执行 PAC —— refreshProxy 现在第一行就短路，且 setProxyEnabled(false)
//      会停掉重探循环、清空代理状态，做到「零探测、零拉取、零求值」。
// P1-2 同步子进程阻塞主进程 —— 原 reg.exe / PowerShell / scutil / gsettings 全部用
//      execFileSync（4-6s 超时）跑在 Electron 主进程里，冷启动会让窗口无响应。现在全部改
//      child_process.execFile 异步回调 + Promise，并且 refreshProxy 加了**并发去重**
//      （同一时刻只有一个探测在跑，30s 周期不会叠加）。
// P2 次级缺陷：
//      · parseWinProxyServer 不再把 socks= 键当 HTTP 代理，识别后明确标记 unsupported 并跳过；
//      · 读取 ProxyOverride（Windows 例外列表）并合入绕过判定；AutoDetect 若开启则在诊断里
//        明示「已忽略自动检测」；
//      · /diag 的来源校验（Origin/Referer，非本应用来源拒绝返回代理细节）在 server.js 侧实现；
//      · 补 Proxy-Authorization（凭据来自 user:pass@ 或 ProxyUser/ProxyPass，绝不进日志/诊断）。
//
// 设计约束：
//   · 本机回环与 NO_PROXY / ProxyOverride 命中一律直连（避免自代理死循环）；
//   · 只支持 http/https 代理（CONNECT）；socks 明确标记 unsupported，绝不误当 HTTP 代理；
//   · 代理地址里的 user:pass 在解析阶段就被剥离出 url，快照与日志永远不带出凭据；
//   · 任何探测失败都按「DIRECT」降级——代理是增强项，绝不能成为业务失败点。
'use strict';

const http = require('http');
const https = require('https');
const net = require('net');
const os = require('os');
const fs = require('fs');
const path = require('path');

const PROXY_UA =
  'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36';

// 运行时状态（enabled 由前端 tpc_settings.useSystemProxy 决定，默认 true = 自动探测并启用）
const PROXY = {
  enabled: true,
  mode: 'none',        // env / winreg / sys / pac / none
  url: '',
  host: '',
  port: 0,
  scheme: 'http',
  auth: null,          // { user, password } —— 仅内存，绝不进快照/日志/诊断
  reason: '',
  pacUrl: '',
  pacPlaintext: false, // PAC 走明文 HTTP（诊断里提示风险）
  override: [],        // Windows ProxyOverride 例外列表（已合入绕过判定）
  autoDetect: false,   // 注册表 AutoDetect 是否开启
  autoDetectIgnored: false, // 开了 AutoDetect 但本程序刻意不求值 WPAD → 诊断里明示「已忽略自动检测」
  unsupported: '',     // 探测到但不支持的代理类型（socks 等），诊断里明示
  lastProbeAt: 0,
  probes: 0,
  lastProbeMs: 0,
};

const PROXY_REFRESH_MS = parseInt(process.env.TINGYOU_PROXY_REFRESH_MS || '30000', 10);
const PROXY_CONNECT_TIMEOUT_MS = parseInt(process.env.TINGYOU_PROXY_CONNECT_TIMEOUT_MS || '10000', 10);
const PAC_WORKER_TIMEOUT_MS = parseInt(process.env.TINGYOU_PAC_TIMEOUT_MS || '1200', 10);
// P0 修复：默认明文 wpad 探测**已删除**。保留该常量为 null 只为让历史调用点/文档能显式看到
// 「默认探测已取消」这件事，任何代码都不允许再把它当候选地址。
const PAC_DEFAULT_URL = null;
const PROXY_BYPASS_LOOPBACK = ['127.0.0.1', 'localhost', '::1', '0.0.0.0', '[::1]'];

// ---------------------------------------------------------------- bypass
function parseNoProxy() {
  const raw = process.env.NO_PROXY || process.env.no_proxy || '';
  return String(raw).split(',').map((s) => s.trim().toLowerCase()).filter(Boolean);
}

// Windows ProxyOverride（"*.corp.com;10.1.1.1;<local>"）→ 规范化匹配项
function parseProxyOverride(raw) {
  const s = String(raw || '');
  if (!s.trim()) return [];
  return s.split(';').map((x) => x.trim().toLowerCase()).filter((x) => x && x !== '<local>');
}

// 生效的绕过清单 = 环境变量 NO_PROXY + 注册表 ProxyOverride（后者是本轮 P2 新增）
function proxyBypassList() {
  return parseNoProxy().concat(PROXY.override || []);
}

// NO_PROXY 语义按 curl 实现：支持 "*"、精确主机、*.suffix、裸 suffix、host:port
function proxyBypass(hostname) {
  const h = String(hostname || '').toLowerCase();
  if (!h) return true;
  if (PROXY_BYPASS_LOOPBACK.indexOf(h) >= 0) return true;
  for (const pat of proxyBypassList()) {
    if (pat === '*') return true;
    if (pat === h) return true;
    if (pat.indexOf('*.') === 0 && h.endsWith(pat.slice(1))) return true;
    if (h.endsWith('.' + pat)) return true;
    const ci = pat.lastIndexOf(':');
    if (ci > 0 && pat.slice(0, ci) === h) return true;
  }
  return false;
}

// ---------------------------------------------------------------- 地址解析
// 接受 "http://h:p" / "h:p" / "https://h:p"；socks 返回 { unsupported } 供上层明示不支持。
// 凭据（user:pass@）会保留在返回对象的 auth 字段（仅供 CONNECT 认证用），
// 但**不进入 url** —— 这样快照/日志/诊断天然不带凭据。
function parseProxyUrl(raw) {
  const s = String(raw || '').trim();
  if (!s) return null;
  let scheme = 'http';
  let rest = s;
  const m = /^([a-zA-Z][a-zA-Z0-9+.-]*):\/\//.exec(s);
  if (m) { scheme = m[1].toLowerCase(); rest = s.slice(m[0].length); }
  if (scheme !== 'http' && scheme !== 'https') return { unsupported: scheme };
  rest = rest.replace(/\/.*$/, '');
  let auth = null;
  if (rest.indexOf('@') >= 0) {
    const credRaw = rest.slice(0, rest.lastIndexOf('@'));
    rest = rest.slice(rest.lastIndexOf('@') + 1); // 丢掉凭据（只留 host:port）
    if (credRaw) {
      const ci = credRaw.indexOf(':');
      auth = ci < 0
        ? { user: decodeURIComponent(credRaw), password: '' }
        : { user: decodeURIComponent(credRaw.slice(0, ci)), password: decodeURIComponent(credRaw.slice(ci + 1)) };
    }
  }
  let host = rest;
  let port = scheme === 'https' ? 443 : 80;
  const ci2 = rest.lastIndexOf(':');
  if (ci2 > 0 && rest.indexOf(']') < 0) {
    host = rest.slice(0, ci2);
    const p = parseInt(rest.slice(ci2 + 1), 10);
    if (p > 0 && p < 65536) port = p;
  } else if (ci2 > 0 && rest.indexOf(']:') >= 0) {
    const idx = rest.indexOf(']:');
    host = rest.slice(0, idx + 1);
    const p = parseInt(rest.slice(idx + 2), 10);
    if (p > 0 && p < 65536) port = p;
  }
  host = host.replace(/^\[|\]$/g, '');
  if (!host) return null;
  return { scheme: scheme, host: host, port: port, url: scheme + '://' + host + ':' + port, auth: auth };
}

// ---------------------------------------------------------------- ① 环境变量
const ENV_KEYS = [
  ['HTTPS_PROXY', 'https_proxy'],
  ['HTTP_PROXY', 'http_proxy'],
  ['ALL_PROXY', 'all_proxy'],
];
function probeEnvProxy() {
  for (const [UPPER, lower] of ENV_KEYS) {
    const raw = process.env[UPPER] || process.env[lower];
    if (!raw) continue;
    const p = parseProxyUrl(raw);
    if (p && p.unsupported) return { unsupported: p.unsupported, source: 'env', sourceKey: UPPER };
    if (p) return Object.assign(p, { source: 'env', sourceKey: UPPER });
  }
  return null;
}

// ---------------------------------------------------------------- 异步子进程（P1-2）
// 所有系统探测都走这里：child_process.execFile + Promise，**绝不使用 execFileSync**。
// 超时由 execFile 的 timeout 保证（到点 kill 子进程），回调里绝不抛异常。
const UTF8 = { encoding: 'utf8', windowsHide: true, maxBuffer: 1024 * 1024 };
function execFileAsync(file, args, timeoutMs) {
  return new Promise((resolve) => {
    let cp;
    try { cp = require('child_process'); } catch (_) { resolve(null); return; }
    try {
      cp.execFile(file, args, Object.assign({ timeout: timeoutMs }, UTF8), (err, stdout) => {
        if (err) { resolve(null); return; }
        resolve(String(stdout || ''));
      });
    } catch (_) { resolve(null); }
  });
}

// ---------------------------------------------------------------- ② Windows 注册表
// Windows ProxyServer 三种形态：
//   "127.0.0.1:7890"                                   → 所有协议同一代理
//   "http=127.0.0.1:7890;https=127.0.0.1:7891"          → 按协议分列，优先 https
//   "socks=127.0.0.1:7891"                             → 本轮 P2-1：**不再**误当 HTTP 代理
function parseWinProxyServer(server) {
  const s = String(server || '').trim();
  if (!s) return null;
  if (s.indexOf('=') < 0) {
    const p = parseProxyUrl(s);
    return p && !p.unsupported ? p : null;
  }
  const parts = {};
  for (const seg of s.split(';')) {
    const kv = seg.split('=');
    if (kv.length !== 2) continue;
    parts[kv[0].trim().toLowerCase()] = kv[1].trim();
  }
  // P2-1：只认 https / http 两个键。socks= 的端口绝不能按 http 解析（否则会向 SOCKS 端口
  // 发 CONNECT，必然失败并给出错误归因）。
  for (const key of ['https', 'http']) {
    if (!parts[key]) continue;
    const p = parseProxyUrl(parts[key]);
    if (p && !p.unsupported) return p;
  }
  if (parts.socks) {
    // 明确标记不支持，交给 setProxyState 输出「检测到 socks 代理…当前直连」
    return { unsupported: 'socks', source: 'winreg', sourceKey: 'socks' };
  }
  return null;
}

// 统一的注册表值 → 代理描述（reg.exe 文本与 PowerShell JSON 两条路径共用）
function regValuesToProxy(v) {
  const enable = (v.enable === 1 || v.enable === true);
  const server = String(v.server || '').trim();
  const autoUrl = String(v.autoUrl || '').trim();
  const override = String(v.override || '').trim();
  const autoDetect = (v.autoDetect === 1 || v.autoDetect === true);
  const cred = (typeof v.proxyUser === 'string' && v.proxyUser) ? {
    user: v.proxyUser,
    password: typeof v.proxyPass === 'string' ? v.proxyPass : '',
  } : null;
  const base = { proxyOverride: parseProxyOverride(override), autoDetect: autoDetect };
  if (enable && server) {
    const parsed = parseWinProxyServer(server);
    if (parsed && !parsed.unsupported) {
      return Object.assign(parsed, base, {
        source: 'winreg',
        auth: parsed.auth || cred || null,
      });
    }
    if (parsed && parsed.unsupported) {
      return Object.assign({}, base, { unsupported: parsed.unsupported, source: 'winreg', sourceKey: parsed.sourceKey });
    }
  }
  if (autoUrl) return Object.assign({ pacUrl: autoUrl, source: 'winreg' }, base);
  // P2-2：即使没探测到可用代理，也要把 ProxyOverride / AutoDetect 两个「诊断事实」带回去，
  // 否则上层无法在诊断里说明「已读取例外列表」「已忽略自动检测」。
  if (base.proxyOverride.length || base.autoDetect) return Object.assign({ source: 'winreg' }, base);
  return null;
}

// reg.exe 文本输出解析：ProxyEnable REG_DWORD 0x1 / ProxyServer REG_SZ h:p / AutoConfigURL REG_SZ url
function regTextToProxy(text) {
  const t = String(text || '');
  const pick = (name) => {
    const re = new RegExp(name + '\\s+REG_SZ\\s+([^\\r\\n]+)');
    const m = re.exec(t);
    return m ? m[1].trim() : '';
  };
  const dword = (name) => {
    const re = new RegExp(name + '\\s+REG_DWORD\\s+(0x[0-9a-fA-F]+|\\d+)');
    const m = re.exec(t);
    if (!m) return 0;
    return m[1].indexOf('0x') === 0 ? parseInt(m[1], 16) : parseInt(m[1], 10);
  };
  return regValuesToProxy({
    enable: dword('ProxyEnable'),
    server: pick('ProxyServer'),
    autoUrl: pick('AutoConfigURL'),
    override: pick('ProxyOverride'),
    autoDetect: dword('AutoDetect'),
    proxyUser: pick('ProxyUser'),
    proxyPass: pick('ProxyPass'),
  });
}

// PowerShell ConvertTo-Json 形态（ProxyEnable 可能是 1 或 true）
function regJsonToProxy(o) {
  if (!o || typeof o !== 'object') return null;
  const num = (k) => (o[k] === true ? 1 : Number(o[k]) === 1 ? 1 : 0);
  return regValuesToProxy({
    enable: num('ProxyEnable'),
    server: typeof o.ProxyServer === 'string' ? o.ProxyServer : '',
    autoUrl: typeof o.AutoConfigURL === 'string' ? o.AutoConfigURL : '',
    override: typeof o.ProxyOverride === 'string' ? o.ProxyOverride : '',
    autoDetect: num('AutoDetect'),
    proxyUser: typeof o.ProxyUser === 'string' ? o.ProxyUser : '',
    proxyPass: typeof o.ProxyPass === 'string' ? o.ProxyPass : '',
  });
}

// 异步读注册表（P1-2：原本 execFileSync 会阻塞主进程数秒）
async function probeWinRegistry() {
  const onWin = process.platform === 'win32';
  if (!onWin && !process.env.TINGYOU_FORCE_WINREG) return null;
  // 测试/诊断注入点：给出与注册表等价的值（非 Windows 环境也能验证解析与接管逻辑）
  if (process.env.TINGYOU_REG_JSON) {
    let o = null;
    try { o = JSON.parse(process.env.TINGYOU_REG_JSON); } catch (_) { return null; }
    return regJsonToProxy(o);
  }
  if (!onWin) return null;
  const KEY = 'HKCU\\Software\\Microsoft\\Windows\\CurrentVersion\\Internet Settings';
  const text = await execFileAsync('reg.exe', ['query', KEY], 4000);
  if (text) {
    const parsed = regTextToProxy(text);
    if (parsed && (parsed.host || parsed.pacUrl || parsed.unsupported)) return parsed;
  }
  const ps = "Get-ItemProperty -Path 'HKCU:\\Software\\Microsoft\\Windows\\CurrentVersion\\Internet Settings' | Select-Object ProxyEnable,ProxyServer,ProxyOverride,ProxyUser,ProxyPass,AutoConfigURL,AutoDetect | ConvertTo-Json -Compress";
  const json = await execFileAsync('powershell.exe', ['-NoProfile', '-NonInteractive', '-Command', ps], 6000);
  if (!json) return null;
  let o = null;
  try { o = JSON.parse(json); } catch (_) { return null; }
  return regJsonToProxy(o);
}

// ---------------------------------------------------------------- ③ mac / linux 系统设置
async function probeSysProxy() {
  if (process.platform === 'win32' && !process.env.TINGYOU_FORCE_SYS) return null;
  if (process.platform === 'darwin') {
    const t = await execFileAsync('scutil', ['--proxy'], 4000);
    if (!t) return null;
    const en = /HTTPSEnable\s*:\s*1/.test(t) || /HTTPEnable\s*:\s*1/.test(t);
    const host = (/HTTPSProxy\s*:\s*([^\s]+)/.exec(t) || /HTTPProxy\s*:\s*([^\s]+)/.exec(t) || [])[1] || '';
    const port = (/HTTPSPort\s*:\s*(\d+)/.exec(t) || /HTTPPort\s*:\s*(\d+)/.exec(t) || [])[1] || '';
    if (!(en && host && port)) return null;
    const p = parseProxyUrl(host + ':' + port);
    return p ? Object.assign(p, { source: 'sys' }) : null;
  }
  if (process.platform === 'linux') {
    // 三次 gsettings 串行但全异步；任一失败即放弃（不阻塞主线程）
    const mode = await execFileAsync('gsettings', ['get', 'org.gnome.system.proxy', 'mode'], 4000);
    if (!mode || mode.indexOf('manual') < 0) return null;
    const host = await execFileAsync('gsettings', ['get', 'org.gnome.system.proxy.https', 'host'], 4000);
    const port = await execFileAsync('gsettings', ['get', 'org.gnome.system.proxy.https', 'port'], 4000);
    const h = String(host || '').replace(/'/g, '').trim();
    const n = parseInt(String(port || '').trim(), 10);
    if (!h || !(n > 0)) return null;
    const p = parseProxyUrl(h + ':' + n);
    return p ? Object.assign(p, { source: 'sys' }) : null;
  }
  return null;
}


// ---------------------------------------------------------------- ④ PAC（仅显式配置时启用）
// P0 修复要点见文件头。此处只负责：拉脚本（带体量/协议校验）→ 交子进程求值 → 结果白名单校验。
let pacCache = { url: '', script: '', fetchedAt: 0 };

// PAC 脚本拉取：不经代理（避免「为拿代理配置而需要代理」的循环）。
// 本轮变更：① 默认 wpad 候选已删除，只接受显式传入的地址；② 记录是否明文，供诊断提示；
//          ③ 拒绝非常规协议；④ 体量上限 512KB。
function pacFetchUrl(candidate) {
  return new Promise((resolve) => {
    let u;
    try { u = new URL(candidate); } catch (_) { resolve(null); return; }
    if (u.protocol !== 'http:' && u.protocol !== 'https:') { resolve(null); return; }
    const lib = u.protocol === 'https:' ? https : http;
    let req;
    try {
      req = lib.request({
        hostname: u.hostname,
        port: u.port || (u.protocol === 'https:' ? 443 : 80),
        path: u.pathname + u.search,
        method: 'GET',
        headers: { 'User-Agent': PROXY_UA },
        timeout: 6000,
      }, (res) => {
        if (res.statusCode !== 200) { try { res.resume(); } catch (_) { } resolve(null); return; }
        const chunks = [];
        let size = 0;
        res.on('data', (c) => {
          size += c.length;
          if (size > 512 * 1024) { try { req.destroy(); } catch (_) { } return; }
          chunks.push(c);
        });
        res.on('end', () => resolve(Buffer.concat(chunks).toString('utf8')));
        res.on('error', () => resolve(null));
      });
    } catch (_) { resolve(null); return; }
    req.on('error', () => resolve(null));
    req.on('timeout', () => { try { req.destroy(); } catch (_) { } resolve(null); });
    req.end();
  });
}

// ---- PAC 求值 worker（一次性子进程；主进程绝不执行 PAC 脚本）------------------------
// 由 spawn(process.execPath, [workerPath]) 拉起，脚本从 stdin 读入，结果写 stdout 一行。
// 硬超时由父进程计时并 kill；worker 自身也设超时兜底。
const PAC_WORKER_SRC = [
  "'use strict';",
  "const vm = require('vm');",
  "// 助手函数必须定义在 context 内部（不注入宿主函数对象），否则 helper.constructor 仍可翻出 Function。",
  "const HELPERS = [",
  "  'function isPlainHostName(h){return String(h).indexOf(\".\")<0}',",
  "  'function dnsDomainIs(h,d){var s=String(h),t=String(d);return s.length>=t.length&&s.slice(-t.length)===t}',",
  "  'function localHostOrDomainIs(h,d){var s=String(h),t=String(d);return s===t||s.split(\".\").slice(1).join(\".\")===t}',",
  "  'function isResolvable(){return true}',",
  "  'function isInNet(h,pat){var a=String(h).split(\".\"),b=String(pat).split(\".\");if(a.length!==4||b.length!==4)return false;if(String(pat)===\"255.255.255.255\")return true;for(var i=0;i<4;i++){if(Number(b[i])!==255&&Number(b[i])!==Number(a[i]))return false}return true}',",
  "  'function dnsResolve(h){return String(h)}',",
  "  'function myIpAddress(){return \"127.0.0.1\"}',",
  "  'function shExpMatch(str,shexp){var s=String(str),p=String(shexp);if(p===\"*\")return true;var si=0,pi=0,star=-1,ss=0;while(si<s.length){if(pi<p.length&&(p[pi]===\"?\"||p[pi].toLowerCase()===s[si].toLowerCase())){si++;pi++}else if(pi<p.length&&p[pi]===\"*\"){star=pi++;ss=si}else if(star>=0){pi=star+1;si=++ss}else{return false}}while(pi<p.length&&p[pi]===\"*\")pi++;return pi===p.length}',",
  "  'function weekdayRange(){return true}',",
  "  'function dateRange(){return true}',",
  "  'function timeRange(){return true}',",
  "  'function alert(){}',",
  "].join('\\n');",
  "let raw = '';",
  "process.stdin.setEncoding('utf8');",
  "process.stdin.on('data', (c) => { raw += c; });",
  "let done = false;",
  "const finish = (out) => {",
  "  if (done) return; done = true;",
  "  // write 回调里再 exit，确保小体量结果真的刷进管道（直接 exit 可能截断 stdout）",
  "  const bye = () => { try { process.exit(0); } catch (e) { } };",
  "  try { process.stdout.write(String(out), bye); } catch (e) { bye(); }",
  "  // 兜底：若 write 回调因管道异常未触发，最多 150ms 后也强制退出",
  "  setTimeout(bye, 150);",
  "};",
  "process.stdin.on('end', () => {",
  "  try {",
  "    let job = null;",
  "    try { job = JSON.parse(raw); } catch (e) { finish(''); return; }",
  "    // 核心安全边界：null 原型 context + 禁止代码生成。",
  "    // 实测：{} 原型 context 下 this.constructor === 宿主 Object → 能拿到宿主 Function；",
  "    //       Object.create(null) 下 this.constructor 为 undefined，EvalError 前置拦截。",
  "    const sandbox = vm.createContext(Object.create(null), { codeGeneration: { strings: false, wasm: false } });",
  "    vm.runInContext(HELPERS, sandbox, { timeout: 200 });",
  "    var src = 'function FindProxyForURL(u,h){' + String(job.body || '') + '}';",
  "    // 用 fromCharCode(10) 拼换行，避免任何字符串转义层数问题把 '\\\\n' 变成字面反斜杠",
  "    src += String.fromCharCode(10) + ';typeof FindProxyForURL === \"function\" ? FindProxyForURL(' + JSON.stringify(String(job.url || '')) + ',' + JSON.stringify(String(job.host || '')) + ') : \"DIRECT\";';",
  "    var ret = vm.runInContext(src, sandbox, { timeout: 800 });",
  "    finish(typeof ret === 'string' ? ret : '');",
  "  } catch (e) { finish(''); }",
  "});",
  "setTimeout(() => finish(''), 1000);",
].join('\n');

let pacWorkerPath = null;
function ensurePacWorker() {
  // 按内容哈希命名：源码一改必然落新文件，绝不会读到上一轮遗留的陈旧 worker
  const h = require('crypto').createHash('sha256').update(PAC_WORKER_SRC).digest('hex').slice(0, 16);
  if (pacWorkerPath && pacWorkerPath.indexOf(h) >= 0 && fs.existsSync(pacWorkerPath)) return pacWorkerPath;
  const dir = path.join(os.tmpdir(), 'tingyou-pac-worker');
  try { fs.mkdirSync(dir, { recursive: true }); } catch (_) { }
  const p = path.join(dir, 'pac-worker-' + h + '.js');
  fs.writeFileSync(p, PAC_WORKER_SRC, { mode: 0o600 });
  pacWorkerPath = p;
  return p;
}

// 把完整 PAC 脚本拆成「函数体」——worker 里只接 body，不接可执行任意语句的整段脚本。
// 若解析不出 FindProxyForURL 的函数体，直接判定不可求值（返回 null），绝不退化成「整段求值」。
function extractPacBody(script) {
  const s = String(script || '');
  const idx = s.search(/function\s+FindProxyForURL\s*\(/);
  if (idx < 0) return null;
  const openIdx = s.indexOf('{', idx);
  if (openIdx < 0) return null;
  let depth = 0;
  for (let i = openIdx; i < s.length; i++) {
    const ch = s[i];
    if (ch === '{') depth++;
    else if (ch === '}') {
      depth--;
      if (depth === 0) return s.slice(openIdx + 1, i);
    }
  }
  return null;
}

// 求值一次（子进程）。返回原始字符串或 null；**不信任**返回值，调用方必须再走 pacSanitize。
function pacEvaluateIsolated(script, url) {
  return new Promise((resolve) => {
    const body = extractPacBody(script);
    if (!body) { resolve(null); return; }
    let cp;
    try { cp = require('child_process'); } catch (_) { resolve(null); return; }
    let worker;
    try {
      worker = cp.spawn(process.execPath, [ensurePacWorker()], { windowsHide: true, stdio: ['pipe', 'pipe', 'ignore'] });
    } catch (_) { resolve(null); return; }
    let out = '';
    let settled = false;
    const finish = (v) => {
      if (settled) return;
      settled = true;
      try { clearTimeout(timer); } catch (_) { }
      try { if (worker && worker.kill) worker.kill('SIGKILL'); } catch (_) { }
      resolve(v);
    };
    const timer = setTimeout(() => finish(null), PAC_WORKER_TIMEOUT_MS);
    if (timer.unref) timer.unref();
    worker.stdout.on('data', (c) => {
      out += c.toString('utf8');
      if (out.length > 4096) finish(null);   // 输出异常膨胀 → 直接判失败
    });
    worker.on('error', () => finish(null));
    worker.on('close', () => finish(out ? out.trim() : null));
    try {
      const host = (() => { try { return new URL(url).hostname; } catch (_) { return ''; } })();
      worker.stdin.end(JSON.stringify({ body: body, url: String(url || ''), host: host }));
    } catch (_) { finish(null); }
  });
}

// 结果白名单校验：只接受 DIRECT / PROXY host:port 语法。
// 即便 worker 被攻破回传了一堆垃圾，主进程也只会看到「一个合法形态的代理串」或 null。
// 严格到每一项都必须带端口：PAC 里合法写法是 "PROXY h:p"，无端口的代理目标没有意义。
const PAC_RESULT_RE = /^[A-Za-z0-9.\-_:\[\]]+:\d{1,5}$/;
function pacSanitize(ret) {
  const s = String(ret || '').trim();
  if (!s || s.length > 512) return null;
  const parts = s.split(';').map((x) => x.trim()).filter(Boolean);
  if (!parts.length || parts.length > 8) return null;
  for (const seg of parts) {
    if (/^DIRECT$/i.test(seg)) continue;
    const m = /^(PROXY|HTTP|HTTPS)\s+([^\s]+)$/i.exec(seg);
    if (!m) return null;
    if (!PAC_RESULT_RE.test(m[2])) return null;   // 必须是 host:port
    const port = parseInt(m[2].slice(m[2].lastIndexOf(':') + 1), 10);
    if (!(port > 0 && port < 65536)) return null;
    if (/^[A-Za-z0-9.\-_:\[\]]+$/.test(m[2]) === false) return null;
  }
  return s;
}

// 兼容旧调用签名的主入口：**异步**（原同步版用 spawnSync 一次性起子进程，虽不在主进程求值，
// 但仍是同步阻塞调用，与 P1-2「探测链全程异步、零同步子进程」的要求冲突，故整体移除）。
// 生产路径 probePac → pacEvaluateIsolated；本函数保留为同语义的 async 包装，便于测试与外部调用。
async function pacEvaluate(script, url) {
  return pacEvaluateIsolated(script, url);
}

// "PROXY h:p; DIRECT" → 第一个可用 PROXY；全无则 { direct:true }
function pacPickProxy(resultStr) {
  const s = String(resultStr || '');
  if (!s) return null;
  for (const part of s.split(';')) {
    const seg = part.trim();
    if (!/^(PROXY|HTTP|HTTPS)\s+/i.test(seg)) continue;
    const target = seg.replace(/^(PROXY|HTTP|HTTPS)\s+/i, '').trim();
    const p = parseProxyUrl(target);
    if (p && !p.unsupported) return p;
  }
  return { direct: true };
}

// 拉脚本 + 对真实业务域名求值；命中给代理才返回代理信息（否则 null → 直连）
// P0 修复：candidates 只来自「显式配置」（注册表 AutoConfigURL / 环境变量 TINGYOU_PAC_URL），
//          默认 wpad 明文探测已彻底移除。
async function probePac(explicitUrl) {
  const candidates = [];
  if (explicitUrl) candidates.push(explicitUrl);
  const envUrl = process.env.TINGYOU_PAC_URL;
  if (envUrl && candidates.indexOf(envUrl) < 0) candidates.push(envUrl);
  for (const c of candidates) {
    if (!c || !/^(http|https):\/\//i.test(c)) continue;
    let script = '';
    if (pacCache.url === c && pacCache.script && Date.now() - pacCache.fetchedAt < 10 * 60 * 1000) {
      script = pacCache.script;
    } else {
      script = await pacFetchUrl(c);
      if (!script) continue;
      pacCache = { url: c, script: script, fetchedAt: Date.now() };
    }
    PROXY.pacUrl = c;
    PROXY.pacPlaintext = !/^https:\/\//i.test(c);
    for (const h of ['tingyou.fm', 'www.yitingshu.com', 'api.bilibili.com']) {
      const raw = await pacEvaluateIsolated(script, 'https://' + h + '/');
      const clean = pacSanitize(raw);
      const pick = clean ? pacPickProxy(clean) : null;
      if (pick && pick.host) {
        return { scheme: pick.scheme || 'http', host: pick.host, port: pick.port, url: pick.url, source: 'pac', pacUrl: c, pacHost: h, auth: pick.auth || null };
      }
    }
    return null;
  }
  return null;
}


// ---------------------------------------------------------------- 状态维护
function clearProxyState() {
  PROXY.mode = 'none'; PROXY.url = ''; PROXY.host = ''; PROXY.port = 0;
  PROXY.scheme = 'http'; PROXY.auth = null; PROXY.unsupported = '';
  return PROXY;
}

function setProxyState(p) {
  if (!p) {
    clearProxyState();
    PROXY.reason = '未探测到系统代理，当前直连';
    return PROXY;
  }
  // P2-2：ProxyOverride 与本轮探测到的 autoDetect 标记都要落进状态（诊断可读）
  if (p.proxyOverride && p.proxyOverride.length) PROXY.override = p.proxyOverride.slice(0);
  if (typeof p.autoDetect === 'boolean') PROXY.autoDetect = p.autoDetect;
  if (p.unsupported) {
    clearProxyState();
    const kind = p.unsupported;
    PROXY.unsupported = kind;
    PROXY.reason = '检测到 ' + kind + ' 代理（' + (p.sourceKey || kind) + '），但本程序仅支持 http/https CONNECT 隧道，'
      + (kind === 'socks' ? '不会把它当成 HTTP 代理使用，' : '') + '当前直连';
    return PROXY;
  }
  PROXY.unsupported = '';   // 命中可用代理 → 清掉上一轮的「不支持类型」标记
  PROXY.mode = p.source || 'none';
  PROXY.host = p.host;
  PROXY.port = p.port;
  PROXY.scheme = p.scheme || 'http';
  PROXY.url = p.url;
  PROXY.auth = p.auth || null;      // 仅内存；proxySnapshot 永远不输出
  const byMode = {
    env: '环境变量 ' + (p.sourceKey || 'HTTPS_PROXY') + ' = ' + p.url,
    winreg: 'Windows 系统代理（Internet Settings · ProxyServer） = ' + p.url,
    sys: '系统设置代理 = ' + p.url,
    pac: 'PAC 自动配置（' + (p.pacUrl || '') + '）为 ' + (p.pacHost || '上游域名') + ' 指定 = ' + p.url,
  };
  PROXY.reason = byMode[PROXY.mode] || ('代理 ' + p.url);
  if (PROXY.auth) PROXY.reason += '（代理要求认证，凭据不显示）';
  return PROXY;
}

// 探测并刷新。优先级：env → Windows 注册表 → 系统设置 → PAC（仅显式配置）。
//
// v1.1.11 第 2 轮返修：
//   · P1-1：**函数第一行**就判 enabled —— 关闭态不探测、不拉 PAC、不求值任何脚本。
//   · P1-2：全程 await 异步子进程，无任何 execFileSync；并用 refreshInFlight 做并发去重，
//           30s 周期与手动刷新叠加时只会有一个探测在跑。
let refreshInFlight = null;

async function refreshProxy() {
  // P1-1 核心短路：开关关闭 → 立即返回，零网络、零子进程、零脚本求值
  if (!PROXY.enabled) {
    clearProxyState();
    PROXY.override = [];
    PROXY.autoDetect = false;
    PROXY.autoDetectIgnored = false;
    PROXY.pacUrl = '';
    PROXY.pacPlaintext = false;
    PROXY.reason = '设置里「使用系统代理」已关闭，当前直连（不做任何代理探测）';
    return PROXY;
  }
  // 并发去重：已有探测在跑就直接复用它的结果，避免周期叠加/重复拉子进程
  if (refreshInFlight) return refreshInFlight;

  refreshInFlight = (async () => {
    const t0 = Date.now();
    PROXY.probes++;
    PROXY.lastProbeAt = t0;
    try {
      const envP = probeEnvProxy();
      if (envP) { setProxyState(envP); return PROXY; }

      const regP = await probeWinRegistry();
      // P2-2：注册表里读到的东西，**无论是否命中可用代理**都要先落进状态 ——
      // ProxyOverride 要合入绕过判定，AutoDetect 要在诊断里明示「已忽略」。
      if (regP) {
        if (regP.proxyOverride && regP.proxyOverride.length) PROXY.override = regP.proxyOverride.slice(0);
        if (typeof regP.autoDetect === 'boolean') PROXY.autoDetect = regP.autoDetect;
        PROXY.autoDetectIgnored = !!regP.autoDetect;   // 本程序从不按 WPAD 求值，开了就等于忽略
      }
      if (regP && regP.host) { setProxyState(regP); return PROXY; }
      if (regP && regP.unsupported) { setProxyState(regP); return PROXY; }
      if (regP && regP.pacUrl) {
        const gotPac = await probePac(regP.pacUrl);
        if (gotPac && gotPac.host) { setProxyState(gotPac); return PROXY; }
        clearProxyState();
        PROXY.pacUrl = regP.pacUrl;
        PROXY.reason = 'PAC 已配置但未对本程序的上游域名生效（' + regP.pacUrl + '），当前直连';
        return PROXY;
      }
      if (regP && regP.autoDetect && !regP.pacUrl) {
        clearProxyState();
        PROXY.autoDetect = true;
        PROXY.autoDetectIgnored = true;
        PROXY.reason = '系统开启了「自动检测设置」（AutoDetect/WPAD），出于安全考虑本程序不自动求值远程脚本，当前直连；'
          + '如需走代理请在系统里配置明确的代理地址，或设置环境变量 HTTPS_PROXY';
        return PROXY;
      }

      const sysP = await probeSysProxy();
      if (sysP) { setProxyState(sysP); return PROXY; }

      const gotPac = await probePac(process.env.TINGYOU_PAC_URL || '');
      if (gotPac && gotPac.host) { setProxyState(gotPac); return PROXY; }
      setProxyState(null);
      return PROXY;
    } finally {
      PROXY.lastProbeMs = Date.now() - t0;
    }
  })();

  try {
    return await refreshInFlight;
  } finally {
    refreshInFlight = null;
  }
}

// ---------------------------------------------------------------- CONNECT 隧道
// Node 原生 agent 不支持「先 CONNECT 再 TLS」：https.Agent 的 TLS 握手是在 createConnection
// 内部由 tls.connect 完成的，所以这里自实现完整两段——
//   ① net.connect 到代理 → 发 CONNECT host:443 → 等 2xx
//   ② 在同一条 socket 上 tls.connect({socket}) 做**端到端** TLS（证书仍按最终域名校验，
//      代理只能看到 CONNECT 目标，看不到明文请求内容）。
// ⚠️ 不能只把裸 TCP socket 交回 https agent：那样 TLS 永远不会发生，请求会以明文 HTTP
//    打到目标站（表现为对端直接断连/超时），是个只在真代理环境下才暴露的隐性故障。
const TLS_OPTION_KEYS = [
  'ca', 'cert', 'key', 'pfx', 'passphrase', 'rejectUnauthorized', 'checkServerIdentity',
  'ciphers', 'minVersion', 'maxVersion', 'secureProtocol', 'secureOptions', 'ALPNProtocols',
  'session', 'servername', 'ecdhCurve', 'honorCipherOrder',
];

// Proxy-Authorization（P2-4）：凭据只在内存里拼成 header，绝不写日志/快照/诊断。
function proxyAuthHeader(auth) {
  if (!auth || !auth.user) return '';
  const raw = String(auth.user) + ':' + String(auth.password || '');
  return 'Proxy-Authorization: Basic ' + Buffer.from(raw, 'utf8').toString('base64') + '\r\n';
}


function makeTunnelAgent(proxy) {
  const agent = new https.Agent({ keepAlive: false, maxSockets: Infinity });
  // 诊断可读信息（不含凭据）
  agent.proxyInfo = { host: proxy.host, port: proxy.port, url: proxy.url, auth: !!proxy.auth };
  agent.createConnection = function (options, callback) {
    const cb = typeof callback === 'function' ? callback : function () { };
    const reqHost = options.host || options.hostname || (options.servername || '');
    const reqPort = options.port || 443;
    let sock = null;
    let settled = false;
    let timer = null;
    const done = (err, s) => {
      if (settled) return;
      settled = true;
      if (timer) { clearTimeout(timer); timer = null; }
      if (err) {
        try { if (sock) sock.destroy(); } catch (_) { }
        if (s && s !== sock) { try { s.destroy(); } catch (_) { } }
        cb(err);
        return;
      }
      cb(null, s);
    };
    const failWith = (message, code, stage, extra) => {
      const e = new Error(message);
      e.code = code;
      e.stage = stage;
      Object.assign(e, extra || {});
      done(e);
    };

    // ① 连代理。P2 补充：https 代理需要先对代理本身做 TLS（原实现明文 TCP 到 TLS-only 代理会失败）
    const isTlsProxy = String(proxy.scheme || 'http') === 'https';
    const onProxySocket = (rawSock) => {
      sock = rawSock;
      timer = setTimeout(() => {
        failWith('代理隧道建立超时（' + proxy.host + ':' + proxy.port + '）', 'ETIMEDOUT', 'connect', { proxyStage: 'tunnel-connect' });
      }, PROXY_CONNECT_TIMEOUT_MS);
      if (timer.unref) timer.unref();

      sock.once('error', (e) => {
        if (settled) return;
        e.proxyStage = e.proxyStage || 'tunnel-socket';
        done(e);
      });

      sock.once('connect', () => {
        const target = reqHost + ':' + reqPort;
        // P2-4：代理需要认证时补 Proxy-Authorization（凭据来自解析阶段，不进日志）
        const head = 'CONNECT ' + target + ' HTTP/1.1\r\nHost: ' + target + '\r\nProxy-Connection: keep-alive\r\n'
          + proxyAuthHeader(proxy.auth) + '\r\n';
        let buf = '';
        const onData = (chunk) => {
          buf += chunk.toString('binary');
          if (buf.length > 8192) {
            sock.removeListener('data', onData);
            failWith('代理 CONNECT 响应过长（' + proxy.host + ':' + proxy.port + '）', 'EPROXY', 'connect', { proxyStage: 'tunnel-connect-response' });
            return;
          }
          const m = /^HTTP\/1\.[01]\s+(\d{3})/.exec(buf);
          if (!m) return;
          sock.removeListener('data', onData);
          // CONNECT 阶段的错误一律归到 connect：这样 classifyNetError 才会给出
          // 「代理未放行 / 代理拒绝」这类可行动提示，而不是误报成 TLS 或读超时。
          if (m[1][0] !== '2') {
            const extraMsg = (m[1] === '407') ? '（代理要求认证：请在系统里配置代理账号，或改用免认证端口）' : '';
            failWith('代理拒绝 CONNECT ' + target + '（HTTP ' + m[1] + '）' + extraMsg, 'EPROXY', 'connect', {
              proxyStage: 'tunnel-connect-response',
              proxyStatus: Number(m[1]),
            });
            return;
          }
          // ② 隧道就绪 → 直接在隧道上做端到端 TLS
          let tls;
          try { tls = require('tls'); } catch (_) { failWith('无法加载 tls 模块', 'EPROXY', 'tls', { proxyStage: 'tunnel-tls' }); return; }
          const opts = { socket: sock, servername: options.servername || reqHost };
          for (const k of TLS_OPTION_KEYS) {
            if (options[k] !== undefined) opts[k] = options[k];
          }
          if (!opts.servername || net.isIP(opts.servername)) delete opts.servername;
          let tlsSock;
          try {
            tlsSock = tls.connect(opts);
          } catch (e) {
            e.proxyStage = 'tunnel-tls';
            done(e);
            return;
          }
          const onTlsFail = (e) => {
            if (settled) return;
            e.proxyStage = e.proxyStage || 'tunnel-tls';
            if (!e.stage) e.stage = 'tls';
            done(e, tlsSock);
          };
          tlsSock.once('error', onTlsFail);
          tlsSock.once('secureConnect', () => {
            tlsSock.removeListener('error', onTlsFail);
            tlsSock.removeListener('close', onTlsFail);
            done(null, tlsSock);
          });
          tlsSock.once('close', () => {
            if (!settled) onTlsFail(Object.assign(new Error('代理隧道在 TLS 握手期间被关闭'), { code: 'ECONNRESET', stage: 'tls' }));
          });
        };
        sock.on('data', onData);
        try { sock.write(head); } catch (e) {
          e.proxyStage = 'tunnel-write';
          done(e);
          return;
        }
      });
    };

    try {
      if (isTlsProxy) {
        let tls;
        try { tls = require('tls'); } catch (_) { failWith('无法加载 tls 模块', 'EPROXY', 'connect', { proxyStage: 'tunnel-connect' }); return undefined; }
        const ps = tls.connect({ host: proxy.host, port: proxy.port, servername: proxy.host, rejectUnauthorized: false });
        ps.once('error', (e) => { e.proxyStage = e.proxyStage || 'tunnel-socket'; done(e); });
        ps.once('secureConnect', () => onProxySocket(ps));
        return undefined;
      }
      const raw = net.connect({ host: proxy.host, port: proxy.port, family: options.family === 4 ? 4 : undefined });
      onProxySocket(raw);
    } catch (e) {
      e.proxyStage = 'tunnel-connect';
      done(e);
      return undefined;
    }
    return undefined;   // 异步经 callback 返回（TLSSocket）
  };
  return agent;
}

let tunnelAgentCache = { key: '', agent: null };
function currentTunnelAgent() {
  if (!PROXY.enabled || !PROXY.host) return null;
  const key = PROXY.scheme + '|' + PROXY.host + ':' + PROXY.port + '|' + (PROXY.auth ? 'auth' : '-');
  if (tunnelAgentCache.key === key && tunnelAgentCache.agent) return tunnelAgentCache.agent;
  tunnelAgentCache = { key: key, agent: makeTunnelAgent({ host: PROXY.host, port: PROXY.port, url: PROXY.url, scheme: PROXY.scheme, auth: PROXY.auth }) };
  return tunnelAgentCache.agent;
}

// 某 host 是否走代理：开关开 + 探测到代理 + 不在 bypass/ProxyOverride 列表
function proxyForHost(hostname) {
  if (!PROXY.enabled) return null;
  if (!PROXY.host) return null;
  if (proxyBypass(hostname)) return null;
  return PROXY;
}

// 注入点：server.js 的 upstreamOptions() 里调用——7 处上游请求点全部经它，一处生效即全覆盖。
// 直连分支**不动** o.agent（保持 v1.1.11 及以前的原有行为，零回归）。
function applyProxyOptions(o, u) {
  const px = proxyForHost(u && u.hostname);
  if (!px) return o;
  const agent = currentTunnelAgent();
  if (agent) {
    o.agent = agent;
    o.__viaProxy = true;
  }
  return o;
}

// /diag 与设置页用的快照。**凭据永不出现**：url 已由 parseProxyUrl 剥除，auth 只给布尔。
// P2 诊断用的「人话」提示列表（前端诊断页直接逐条展示）。
// 只描述事实，**绝不包含凭据**。
function proxyNotes() {
  const notes = [];
  if (PROXY.unsupported) {
    notes.push('检测到 ' + PROXY.unsupported + ' 代理，本程序只支持 http/https CONNECT 隧道，已跳过（不会误当 HTTP 代理使用）');
  }
  if (PROXY.autoDetectIgnored) {
    notes.push('已忽略自动检测（AutoDetect/WPAD）：本程序不自动求值远程下发脚本，需在系统里配置明确的代理地址');
  }
  if (PROXY.pacPlaintext) {
    notes.push('PAC 脚本经明文 HTTP 拉取（' + (PROXY.pacUrl || '') + '），同网段可篡改；建议改用 https PAC 或在系统里直接填代理地址');
  }
  if (PROXY.override && PROXY.override.length) {
    notes.push('已读取系统例外列表 ProxyOverride（' + PROXY.override.length + ' 条），命中即直连');
  }
  if (PROXY.auth) notes.push('代理要求认证：已在 CONNECT 请求里带 Proxy-Authorization，凭据不显示');
  return notes;
}

function proxySnapshot() {
  return {
    useSystemProxy: !!PROXY.enabled,
    proxyActive: !!(PROXY.enabled && PROXY.host),
    proxyMode: PROXY.mode,
    proxyUrl: PROXY.url || '',
    proxyHost: PROXY.host || '',
    proxyPort: PROXY.port || 0,
    proxyScheme: PROXY.scheme || 'http',
    proxyReason: PROXY.reason || '',
    proxyPacUrl: PROXY.pacUrl || '',
    proxyPacPlaintext: !!PROXY.pacPlaintext,
    proxyRequiresAuth: !!PROXY.auth,
    proxyOverride: (PROXY.override || []).slice(0),
    proxyAutoDetect: !!PROXY.autoDetect,
    proxyAutoDetectIgnored: !!PROXY.autoDetectIgnored,
    proxyBypass: proxyBypassList(),
    proxyProbes: PROXY.probes || 0,
    proxyLastProbeMs: PROXY.lastProbeMs || 0,
    proxyUnsupported: PROXY.unsupported || '',
    proxyNotes: proxyNotes(),
  };
}

// 设置开关（前端 tpc_settings.useSystemProxy → 主进程 → 这里）
function setProxyEnabled(v) {
  const on = !(v === false || v === 0 || v === 'false' || v === '0');
  if (PROXY.enabled !== on) {
    PROXY.enabled = on;
    tunnelAgentCache = { key: '', agent: null };   // 换了开关，旧 agent 必须失效
    refreshInFlight = null;
    if (!on) {
      // P1-1：关闭时立刻清空状态并停掉周期探测 —— 之后不会再有任何探测/拉取/求值
      stopProxyRefreshLoop();
      clearProxyState();
      PROXY.override = [];
      PROXY.autoDetect = false;
      PROXY.autoDetectIgnored = false;
      PROXY.pacUrl = '';
      PROXY.pacPlaintext = false;
      PROXY.reason = '设置里「使用系统代理」已关闭，当前直连（不做任何代理探测）';
      pacCache = { url: '', script: '', fetchedAt: 0 };
    }
  }
  return PROXY.enabled;
}

// 定时重探（代理软件启动/关闭后能自愈），失败不抛
let proxyTimer = null;
function startProxyRefreshLoop() {
  if (proxyTimer) return;
  const tick = () => { Promise.resolve().then(() => refreshProxy()).catch(() => { }); };
  if (PROXY.enabled) tick();
  if (PROXY_REFRESH_MS > 0) {
    proxyTimer = setInterval(() => {
      if (!PROXY.enabled) return;   // P1-1：关闭态周期也直接跳过
      tick();
    }, PROXY_REFRESH_MS);
    if (proxyTimer.unref) proxyTimer.unref();
  }
}
function stopProxyRefreshLoop() {
  if (proxyTimer) { clearInterval(proxyTimer); proxyTimer = null; }
}

module.exports = {
  PROXY,
  PROXY_REFRESH_MS,
  PAC_DEFAULT_URL,
  pacEvaluate,
  pacEvaluateIsolated,
  pacSanitize,
  extractPacBody,
  pacPickProxy,
  parseProxyUrl,
  parseWinProxyServer,
  parseProxyOverride,
  regTextToProxy,
  regJsonToProxy,
  probeEnvProxy,
  probeWinRegistry,
  probeSysProxy,
  probePac,
  proxyBypass,
  parseNoProxy,
  proxyBypassList,
  refreshProxy,
  makeTunnelAgent,
  currentTunnelAgent,
  proxyForHost,
  applyProxyOptions,
  proxySnapshot,
  proxyNotes,
  proxyAuthHeader,
  setProxyEnabled,
  startProxyRefreshLoop,
  stopProxyRefreshLoop,
};
