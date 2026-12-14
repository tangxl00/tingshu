import 'dart:convert';
import 'dart:io' show HttpDate;

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:encrypt/encrypt.dart' as enc;
import 'package:shared_preferences/shared_preferences.dart';

/// v2.2.6 · 唔语付费网关客户端（与 iOS WuyuGateway.swift 对称）。
///
/// 真实签名链路（12/12 真实样本验证，见唔语逆向解析报告）：
///   KEY   = "f40787883820a11zd152c83d63265c40"  (32 字节 ASCII → AES-256)
///   IV    = md5(utf8(entityId)).hexdigest()[:16]  (16 字节 ASCII)
///   param = type=qt&trackId=<channelId>&section=<programId>   (蜻蜓)
///           type=xm&trackId=<tid>&title=<urlencoded>&entityId=<eid>  (喜马)
///   t     = 当前毫秒时间戳
///   blob  = urlencode( base64( AES-256-CBC(param + "&now=" + t, KEY, IV, PKCS7) ) )
///   s     = md5( utf8(entityId + param + t) ).hexdigest()
///   URL   = http://47.76.165.64:8891/bp/url2/{entityId}/{blob}?s={s}&t={t}
///
/// 播放：signPlayUrl → resolveToCdn（只跟随 302，Bearer 只发第一跳，剥离后不泄露给 CDN）。
/// token 由深链 tingshu://settoken?jwt= 或「我的 → 建议反馈」粘贴写入，不随云函数下发。

// MARK: - 网关配置模型（保留以兼容云端下发的可选覆盖 + 白名单合并）

class GatewayConfig {
  final String baseUrl;
  final String resolvePath;
  final String method;
  final String authScheme;
  final String responseUrlField;
  final bool enabled;
  final Map<String, String> extraQuery;
  final List<String> allowHosts;

  const GatewayConfig({
    required this.baseUrl,
    required this.resolvePath,
    required this.method,
    required this.authScheme,
    required this.responseUrlField,
    required this.enabled,
    required this.extraQuery,
    required this.allowHosts,
  });

  static GatewayConfig? fromMap(Object? value) {
    if (value is! Map) return null;
    final base = value['baseUrl'];
    final path = value['resolvePath'];
    if (base is! String || !base.startsWith('https://')) return null;
    if (path is! String || path.isEmpty) return null;
    final extra = <String, String>{};
    final q = value['query'] as Map?;
    if (q != null) q.forEach((k, v) => extra['$k'] = '$v');
    final hosts = (value['allowHosts'] as List?)?.whereType<String>().toList() ?? <String>[];
    return GatewayConfig(
      baseUrl: base,
      resolvePath: path.startsWith('/') ? path : '/$path',
      method: ((value['method'] as String?) ?? 'GET').toUpperCase(),
      authScheme: (value['authScheme'] as String?) ?? 'Bearer',
      responseUrlField: (value['urlKeyPath'] as String?) ?? 'url',
      enabled: (value['enabled'] as bool?) ?? true,
      extraQuery: extra,
      allowHosts: hosts,
    );
  }

  Map<String, dynamic> toMap() => <String, dynamic>{
        'baseUrl': baseUrl,
        'resolvePath': resolvePath,
        'method': method,
        'authScheme': authScheme,
        'urlKeyPath': responseUrlField,
        'enabled': enabled,
        'query': extraQuery,
        'allowHosts': allowHosts,
      };

  Uri buildUri({required String source, required int albumId, required int chapterId}) {
    final uri = Uri.parse(baseUrl);
    final query = <String, String>{...extraQuery};
    query['source'] = source;
    query['albumId'] = '$albumId';
    query['chapterId'] = '$chapterId';
    return uri.replace(path: resolvePath, queryParameters: query);
  }

  /// 从点分路径提取直链；仅接受 http(s)。
  static String extractUrl(Object? body, String field) {
    Object? cursor = body;
    for (final key in field.split('.')) {
      if (cursor is! Map) throw const GatewayException.resolveFailed();
      cursor = cursor[key];
    }
    if (cursor is! String || !cursor.startsWith('http')) {
      throw const GatewayException.resolveFailed();
    }
    return cursor;
  }
}

class GatewayException implements Exception {
  final String message;
  /// v2.2.7：鉴权类错误（无授权码/已过期）需透传 UI，解析失败则回落付费提示。
  final bool isAuthError;
  /// v2.3.3：网关已明确判定 token 无效，本地存量码应清除（避免坏码潜伏反复失败）。
  /// 与 isAuthError 区分：authNotSent（未送达）不改这个标记，因为 token 可能是对的。
  final bool invalidateToken;
  const GatewayException._(this.message,
      {this.isAuthError = false, this.invalidateToken = false});

  const GatewayException.notConfigured()
      : this._('网关尚未配置', isAuthError: true);
  const GatewayException.noToken()
      : this._('尚未设置授权码，请在「我的 → 建议反馈」粘贴授权码', isAuthError: true);
  const GatewayException.authExpired()
      : this._('授权码已过期，请在「我的 → 建议反馈」重新粘贴',
              isAuthError: true, invalidateToken: true);
  // v2.3.2：鉴权失败按响应码细分，杜绝把 403 签名错/401 未送达一律误报「已过期」。
  /// 401 LOGIN_REQUIRED——授权码未随请求送达（头部被代理剥离等），不是过期。
  const GatewayException.authNotSent()
      : this._('授权码未能送达服务器，请检查网络后重试', isAuthError: true);
  /// 401 TOKEN_INVALID——授权码字符有误或确已过期，需重贴完整 332 字符。
  /// v2.3.3：明确提示「可能复制时字符损坏」——单字符替换（如 r→z）能通过本地结构校验，
  /// 只有网关验签能识别，用户需重新完整复制，而不是反复重贴同一枚坏码。
  const GatewayException.authInvalid()
      : this._('授权码无效：可能复制时字符有误或损坏，请在「我的 → 建议反馈」重新完整复制粘贴',
              isAuthError: true, invalidateToken: true);
  /// 本地存的授权码结构不完整（如旧版 331 错版）——引导重贴，含诊断信息。
  GatewayException.authIncomplete(String diagnostic)
      : this._('授权码不完整：$diagnostic，请在「我的 → 建议反馈」重新粘贴',
              isAuthError: true, invalidateToken: true);
  /// 403 PLAY_SIGNATURE_INVALID——签名/时间错误，与授权码无关，重试即可。
  /// 仍标 isAuthError 以便透传 UI（而非静默回落「请到 App 收听」误导用户站点收费）。
  const GatewayException.signatureInvalid()
      : this._('播放签名已失效，请稍后重试', isAuthError: true);
  /// v2.3.6：后续跳（第三方 CDN）返回 401——内容权限问题（如蜻蜓「用户未购买」
  /// errorno=2007），与授权码无关。isAuthError=true 透传 UI，invalidateToken 保持
  /// false，绝不清除用户正确的码，避免连累喜马等其它音源。
  GatewayException.contentUnavailable(String detail)
      : this._('该章节授权码无播放权限（$detail），授权码已保留，可播放其它已授权章节',
              isAuthError: true);
  const GatewayException.resolveFailed() : this._('网关解析失败，请稍后重试');

  @override
  String toString() => message;
}

class GatewayConfigStore {
  GatewayConfigStore._();

  static const String cacheKey = 'tingyouGatewayConfigV1';
  static GatewayConfig? _current;

  static GatewayConfig? get current => _current;

  static Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(cacheKey);
    if (raw == null || raw.isEmpty) return;
    try {
      _current = GatewayConfig.fromMap(jsonDecode(raw));
    } catch (_) {
      _current = null;
    }
  }

  static Future<void> apply(Object? jsonValue) async {
    final cfg = GatewayConfig.fromMap(jsonValue);
    final prefs = await SharedPreferences.getInstance();
    if (cfg == null) {
      _current = null;
      await prefs.remove(cacheKey);
      return;
    }
    _current = cfg;
    await prefs.setString(cacheKey, jsonEncode(cfg.toMap()));
  }

  static void resetForTest() => _current = null;
}

/// v2.2.8：授权码验签结果（与 iOS TokenVerifyResult 对称）。
enum TokenVerifyResult { valid, invalid, authNotSent, unknown }

/// v2.3.6：服务端时间校准。
/// 根因：部分设备系统时钟偏差达数十分钟，签名时间戳 t 落在网关 ±5 分钟窗口外，
/// 被判 403 PLAY_SIGNATURE_INVALID（expired_or_future），表现为「播放签名已失效」。
/// 方案：网关每个响应都带 nginx 的 Date 头（可信服务器时间）。首次/过期时请求
/// 网关根路径读 Date，算 offset = 服务器ms − 本地ms 并持久化；sign() 用 now+offset。
/// 校准失败静默降级为本地时间，不阻断播放；成功才刷新，避免错误值污染。
class ServerClock {
  ServerClock._();

  static const String _offsetKey = 'tingyouClockOffsetV1';
  static const String _atKey = 'tingyouClockOffsetAtV1';
  static const String _host = 'http://47.76.165.64:8891';
  /// 校准有效期：5 分钟。过期后下次 resolve/verify 会重新校准。
  static const Duration _maxAge = Duration(minutes: 5);
  static int _offsetMs = 0;
  static bool _loaded = false;

  /// 签名用的"当前服务器时间"（毫秒）。offset 未校准时为 0 → 等价本地时间。
  static int nowMs() => DateTime.now().millisecondsSinceEpoch + _offsetMs;

  static Future<void> load() async {
    if (_loaded) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      _offsetMs = prefs.getInt(_offsetKey) ?? 0;
      final at = prefs.getInt(_atKey) ?? 0;
      // 超过有效期则视为未校准（保留 offset 供离线降级用）
      if (DateTime.now().millisecondsSinceEpoch - at > _maxAge.inMilliseconds) {
        _offsetMs = 0;
      }
      _loaded = true;
    } catch (_) {
      _loaded = true;
    }
  }

  /// 请求网关读 Date 头校准。返回是否成功。失败不抛、不改 offset。
  static Future<bool> calibrate(Dio dio) async {
    try {
      final res = await dio.get<dynamic>(
        '$_host/',
        options: Options(responseType: ResponseType.plain, followRedirects: false,
                         sendTimeout: Duration(milliseconds: 8000),
                         receiveTimeout: Duration(milliseconds: 8000)),
      );
      final date = res.headers.value('date');
      if (date == null || date.isEmpty) return false;
      final serverMs = HttpDate.parse(date).millisecondsSinceEpoch;
      final localMs = DateTime.now().millisecondsSinceEpoch;
      final next = serverMs - localMs;
      _offsetMs = next;
      _loaded = true;
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setInt(_offsetKey, next);
        await prefs.setInt(_atKey, localMs);
      } catch (_) {}
      return true;
    } catch (_) {
      return false;
    }
  }

  /// 入口处调用：未加载则加载；offset 为 0 或已过期则校准一次。
  static Future<void> calibrateIfNeeded(Dio dio) async {
    await load();
    if (_offsetMs != 0) {
      try {
        final prefs = await SharedPreferences.getInstance();
        final at = prefs.getInt(_atKey) ?? 0;
        if (DateTime.now().millisecondsSinceEpoch - at <= _maxAge.inMilliseconds) return;
      } catch (_) {}
    }
    await calibrate(dio);
  }

  /// 仅测试用：注入 offset 与加载态，避免网络依赖。
  static void setForTest(int offsetMs) {
    _offsetMs = offsetMs;
    _loaded = true;
  }
}

/// 网关 token 存储：SharedPreferences + 深链 /「建议反馈」文本框写入。
/// v2.2.6：用户不单独提供授权码输入框——在「建议反馈」里粘贴 JWT 提交即保存。
class GatewayTokenStore {
  GatewayTokenStore._();

  static const String key = 'tingyouGatewayJwtV1';

  /// v2.2.8：JWT 结构校验。三段齐全、签名段 base64 解码为 32 字节、
  /// payload 含非空 uid 且 exp 未过期。拦截少/多字符的截断；字符替换靠网关验签兜底。
  static bool isWellFormed(String jwt) {
    final parts = jwt.split('.');
    if (parts.length != 3 || parts.any((p) => p.isEmpty)) return false;
    try {
      String norm(String s) {
        var t = s.replaceAll('-', '+').replaceAll('_', '/');
        while (t.length % 4 != 0) { t += '='; }
        return t;
      }
      final sig = base64.decode(norm(parts[2]));
      if (sig.length != 32) return false;
      final header = json.decode(utf8.decode(base64.decode(norm(parts[0]))));
      if (header is! Map || header['alg'] != 'HS256') return false;
      final payload = json.decode(utf8.decode(base64.decode(norm(parts[1]))));
      if (payload is! Map) return false;
      final uid = payload['uid'];
      final exp = payload['exp'];
      if (uid is! String || uid.isEmpty) return false;
      if (exp is! num || exp * 1000 <= DateTime.now().millisecondsSinceEpoch) return false;
      return true;
    } catch (_) {
      return false;
    }
  }

  /// v2.3.0：严格长度校验——完整授权码 332 字符、三段 36/251/43。
  /// v2.2.8 的 isWellFormed 放过了 331 错版，这里用整串+三段长度双断言在保存前拦截。
  static bool isExact(String jwt) {
    if (jwt.length != 332 || !isWellFormed(jwt)) return false;
    final parts = jwt.split('.');
    if (parts.length != 3) return false;
    return parts[0].length == 36 && parts[1].length == 251 && parts[2].length == 43;
  }

  /// v2.3.0：授权码诊断文案——实时显示字符数与三段长度是否达标。
  static String diagnostic(String jwt) {
    final parts = jwt.split('.');
    final lengths = parts.map((p) => p.length).join('/');
    if (isExact(jwt)) return '完整：${jwt.length} 字符 · 三段 $lengths ✓';
    return '不完整：${jwt.length} 字符 · 三段 $lengths（完整应为 332 · 36/251/43）';
  }

  static final RegExp _jwtPattern = RegExp(
      r'(?:Bearer\s+)?(eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+)');

  /// 从任意文本中提取第一段 JWT（eyJ 开头三段式，可带 Bearer 前缀）。
  /// 反馈框里可能只有授权码，也可能附带说明文字，取第一段合法 JWT 即视为配置。
  static String? extractJWT(String text) => _jwtPattern.firstMatch(text)?.group(1);

  static Future<String?> read() async {
    final prefs = await SharedPreferences.getInstance();
    final v = prefs.getString(key) ?? '';
    return v.isEmpty ? null : v;
  }

  static Future<void> save(String jwt) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(key, jwt.trim());
  }

  static Future<void> clear() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(key);
  }
}

// MARK: - 真实签名 + 302 解析

/// 唔语 /bp/url2 播放网关（Flutter/Dart 原生实现，与 Python wuyu_signer.py / iOS 对等）。
class WuyuGateway {
  WuyuGateway({Dio? dio})
      : _dio = dio ?? Dio(BaseOptions(
          connectTimeout: const Duration(seconds: 15),
          receiveTimeout: const Duration(seconds: 20),
        ));

  final Dio _dio;

  static const String _key = 'f40787883820a11zd152c83d63265c40';
  static const String host = 'http://47.76.165.64:8891';
  static const String _ua = 'Dart/3.12 (dart:io)';

  /// v2.3.6：从 CDN 401 响应体提取可读原因（如「用户未购买」），失败回退原始截断文本。
  static String _contentDetail(String body) {
    try {
      final obj = jsonDecode(body);
      if (obj is Map) {
        final msg = obj['errormsg'] ?? obj['errorMsg'];
        if (msg is String && msg.isNotEmpty) return msg;
      }
    } catch (_) {}
    return body.length > 60 ? body.substring(0, 60) : body;
  }

  /// md5 十六进制摘要（小写）
  static String _md5hex(String s) => md5.convert(utf8.encode(s)).toString();

  /// IV = md5(entityId) 前 16 个十六进制字符（ASCII 16 字节）
  static String _ivFor(String entityId) => _md5hex(entityId).substring(0, 16);

  /// 构造加密前明文参数串（不含 &now=）
  static String buildParam(
    String entityId,
    String trackId, {
    required String source,
    String? title,
    String? section,
  }) {
    if (source == 'qt') {
      if (section == null) throw ArgumentError('蜻蜓需提供 section(programId)');
      return 'type=qt&trackId=$entityId&section=$section';
    }
    if (source == 'xm') {
      if (title == null) throw ArgumentError('喜马拉雅需提供 title');
      final q = Uri.encodeComponent(title);
      return 'type=xm&trackId=$trackId&title=$q&entityId=$entityId';
    }
    throw ArgumentError('未知来源: $source');
  }

  /// AES-256-CBC + PKCS7 加密 → base64（encrypt 包默认 PKCS7）
  static String _aesCbcBase64(String plain, String iv) {
    final keyBytes = enc.Key.fromUtf8(_key); // 32 字节 → AES-256
    final ivBytes = enc.IV.fromUtf8(iv); // 16 字节
    final encrypter = enc.Encrypter(enc.AES(keyBytes, mode: enc.AESMode.cbc));
    return encrypter.encrypt(plain, iv: ivBytes).base64;
  }

  /// 生成 (blobUrlEncoded, s, t)
  static ({String blob, String s, int t}) sign(
    String entityId,
    String param, {
    int? t,
  }) {
    // v2.3.6：默认时间源改为服务端校准时间，规避设备时钟偏差导致的 403。
    // 显式传 t 时仍用调用方给定值（verify/测试的固定样本不受影响）。
    final ts = t ?? ServerClock.nowMs();
    final tstr = ts.toString();
    final iv = _ivFor(entityId);
    final plain = '$param&now=$tstr';
    final b64 = _aesCbcBase64(plain, iv);
    final blob = Uri.encodeComponent(b64); // + → %2B, / → %2F, = → %3D
    final s = _md5hex(entityId + param + tstr);
    return (blob: blob, s: s, t: ts);
  }

  /// 一步生成网关签名 URL（302 跳转入口，不要直接交给播放器）
  static String signPlayUrl(
    String entityId,
    String trackId, {
    required String source,
    String? title,
    String? section,
    int? t,
  }) {
    final param = buildParam(entityId, trackId, source: source,
                             title: title, section: section);
    final sig = sign(entityId, param, t: t);
    return '$host/bp/url2/$entityId/${sig.blob}?s=${sig.s}&t=${sig.t}';
  }

  /// 只跟随 302 拿最终 CDN 直链，不下载音频正文。
  /// Bearer token 只发第一跳，跳转后自动剥离，不泄露给第三方 CDN。
  Future<String> resolveToCdn(String signedUrl, String token,
      {int maxHops = 6}) async {
    var current = signedUrl;
    var firstHop = true;
    for (var i = 0; i < maxHops; i++) {
      final headers = <String, String>{'User-Agent': _ua};
      if (firstHop && token.isNotEmpty) {
        headers['authorization'] = 'Bearer $token';
      }
      late final Response<dynamic> res;
      try {
        res = await _dio.get<dynamic>(
          current,
          options: Options(
            followRedirects: false,
            validateStatus: (_) => true,
            headers: headers,
          ),
        );
      } catch (_) {
        throw const GatewayException.resolveFailed();
      }
      final status = res.statusCode ?? 0;
      // v2.3.2：鉴权失败按响应码/响应体细分——403 是签名/时间错误，
      // 与授权码无关；401 再分 LOGIN_REQUIRED（未送达）与 TOKEN_INVALID（字符错/过期）。
      // 关键：这里原先把 401/403 一律误报「授权码已过期」，导致用户反复重贴正确的码仍失败。
      // v2.3.6：401 必须按「第几跳」区分，否则会把内容侧错误误判成授权码失效。
      // - 第一跳是网关本体 47.76.165.64（我们带 Bearer）：401 才是授权码问题。
      // - 后续跳是第三方 CDN audio.qtfm.cn（Bearer 已剥离）：401 是内容权限
      //   （实测蜻蜓收费章 errorno=2007「用户未购买」），与授权码无关。
      //   若判成 authInvalid 会触发 invalidateToken 清掉用户正确的码，
      //   导致喜马等其它音源跟着报「尚未设置授权码」——必须避免。
      if (status == 401) {
        final body = res.data?.toString() ?? '';
        if (firstHop) {
          if (body.contains('LOGIN_REQUIRED')) {
            throw const GatewayException.authNotSent();
          }
          throw const GatewayException.authInvalid();
        }
        throw GatewayException.contentUnavailable(_contentDetail(body));
      }
      if (status == 403) {
        throw const GatewayException.signatureInvalid();
      }
      final loc = res.headers.value('Location');
      if ((status == 301 || status == 302 || status == 303 ||
           status == 307 || status == 308) &&
          loc != null && loc.isNotEmpty) {
        current = Uri.parse(current).resolve(loc).toString();
        firstHop = false;
        continue;
      }
      if (status >= 200 && status < 300) return current;
      throw const GatewayException.resolveFailed();
    }
    throw const GatewayException.resolveFailed();
  }

  /// v2.2.8：提交授权码时即时验签。固定真实付费章（钱文忠《玄奘西游记》
  /// cid=505730 / 付费章 29506622）签名请求，只看第一跳：
  /// 401 → invalid；302/200 → valid；网络失败 → unknown（由结构校验兜底）。
  Future<TokenVerifyResult> verify(String token) async {
    if (!GatewayTokenStore.isWellFormed(token)) return TokenVerifyResult.invalid;
    // v2.3.6：设备时钟偏差会让固定样本的签名落在时间窗外、误判 token 无效。
    await ServerClock.calibrateIfNeeded(_dio);
    final signed = signPlayUrl('505730', '505730',
                               source: 'qt', section: '29506622');
    try {
      final res = await _dio.get<dynamic>(
        signed,
        options: Options(
          headers: {'User-Agent': _ua, 'authorization': 'Bearer $token'},
          followRedirects: false,
          validateStatus: (_) => true,
          receiveTimeout: const Duration(seconds: 8),
          connectTimeout: const Duration(seconds: 8),
        ),
      );
      final status = res.statusCode ?? 0;
      if (status == 401) {
        // 区分两种 401：LOGIN_REQUIRED=请求未带 token，TOKEN_INVALID=字符有误。
        final body = res.data?.toString() ?? '';
        return body.contains('LOGIN_REQUIRED')
            ? TokenVerifyResult.authNotSent
            : TokenVerifyResult.invalid;
      }
      if (status >= 200 && status < 400) return TokenVerifyResult.valid;
      return TokenVerifyResult.unknown;
    } catch (_) {
      return TokenVerifyResult.unknown;
    }
  }

  /// 解析付费章节播放地址。source 为 SourceRegistry 值（qingting/wuyuQingting/ximalaya）。
  Future<String> resolve({
    required String source,
    required int albumId,
    required int chapterId,
  }) async {
    final token = await GatewayTokenStore.read();
    if (token == null) throw const GatewayException.noToken();
    // v2.3.2：旧版本（v2.2.x）曾放过 331 错版 token 并持久化，升级后提交校验不会重跑。
    // 播放前用严格校验拦截这类存量错码，并把字符数/三段长度回显，避免误报「已过期」。
    if (!GatewayTokenStore.isExact(token)) {
      // v2.3.3：结构就不合格的存量码直接清除，强制重贴。
      await GatewayTokenStore.clear();
      throw GatewayException.authIncomplete(GatewayTokenStore.diagnostic(token));
    }
    // v2.3.6：签名前先校准服务端时间。失败静默降级为本地时间，不阻断播放。
    await ServerClock.calibrateIfNeeded(_dio);

    final String signed;
    try {
      if (source == 'qingting' || source == 'wuyu_qingting') {
        // 蜻蜓：entityId = trackId = channelId(albumId)，section = programId(chapterId)
        signed = signPlayUrl('$albumId', '$albumId',
                             source: 'qt', section: '$chapterId');
      } else if (source == 'ximalaya') {
        // 喜马：entityId = albumId，trackId = chapterId，title 不参与校验（占位 "x"）
        signed = signPlayUrl('$albumId', '$chapterId',
                             source: 'xm', title: 'x');
      } else {
        throw const GatewayException.resolveFailed();
      }
    } catch (_) {
      throw const GatewayException.resolveFailed();
    }
    try {
      return await resolveToCdn(signed, token);
    } on GatewayException catch (e) {
      // v2.3.3：网关确认 token 无效（401 TOKEN_INVALID）时，本地坏码已无保留价值。
      // 清除它，使下次启动的授权快照变为「未解锁」，音源重新隐藏，用户明确知道要重贴。
      // 注意：LOGIN_REQUIRED（authNotSent）的 invalidateToken=false——那只是没送达。
      if (e.invalidateToken) {
        await GatewayTokenStore.clear();
      }
      rethrow;
    }
  }

  /// 蜻蜓 VIP：签名 + 解析一步到位，返回可直接播的 CDN 直链。
  Future<String> qingtingStream(int channelId, int programId, String token) async {
    final signed = signPlayUrl('$channelId', '$channelId',
                               source: 'qt', section: '$programId');
    return resolveToCdn(signed, token);
  }
}

class WuyuTokenException implements Exception {
  final String message;
  WuyuTokenException(this.message);
  @override
  String toString() => message;
}
