# 听书（Tingshu）

![平台](https://img.shields.io/badge/platform-iOS%20%7C%20Android-blue)
![最新版本](https://img.shields.io/github/v/release/tangxl00/tingshu)
![协议](https://img.shields.io/badge/license-MIT-blue)

**自用听书软件**：iOS / Android 双端，免登录、无广告，聚合多个公开音源，专注长时间收听。

> 非官方个人项目，与任何内容平台无官方关联或背书。应用本身不存储、不修改、不二次分发任何音源内容。

---

## 简介

听书围绕「书架 / 发现 / 热播 / 我的」四个底部 Tab 与独立播放器设计，双端功能对齐：

- **多音源聚合**：听友 FM、B 站、悦听有声书、喜马拉雅、蜻蜓 FM（唔语链路）并行检索，失败源单独透出，不互相拖累；发现页可切换音源与分类。
- **专注收听**：倍速、睡眠定时、断点续播精确到秒、后台播放与锁屏控制、章节目录已听标记。
- **本地化**：收听历史与续播进度全部保存在本机（云同步功能已移除），不依赖账号。
- **持续迭代**：双端同版本发布，测试作为出包门禁，打 `v*` tag 自动生成 Release；启动静默检测更新，「我的」Tab 显示红点，「我的 → 检查更新」显示「有更新」提示，由用户主动触发更新面板。

当前版本：**v2.2.6**（iOS 2.2.6 build 95 / Android 2.2.6+44）。

---

## 功能特性

### 发现与搜索

- 分类浏览：按所选音源展示原始分类；听友 FM 推荐 / 最新 / 热门 / 连载 / 评书，B 站 6 类，悦听 10 类，喜马拉雅 8 类（有声小说 / 广播剧 / 评书 / 儿童故事 / 历史 / 悬疑推理 / 言情 / 科幻），蜻蜓 FM 小说 / 儿童故事 / 文化 / 情感故事 / 教育 / 历史 / 脱口秀 / 评书。
- 音源切换：发现页顶部「音源：」下拉可选全部已启用音源；新音源接入后自动登记、双端一致（由 `SourceRegistry.discoverSources` 统一驱动）。
- 热播榜：独立 Tab，含热播榜 / 上升榜 / 完本榜 / 追更榜四榜。
- 聚合搜索：多个启用音源并行检索，结果按固定顺序拼接，单个源失败不影响其余结果，失败源名在界面提示。
- 搜索自动限定在「有声小说」范围，过滤解说、漫推、短视频等无关内容；Android 端分「听书 / UP 主」两个标签。
- 搜索历史：聚焦搜索框时展示，点填即搜，支持单条删除与一键清空。
- 上拉分页加载，失败可一键重试；分类结果本地缓存，减少重复请求。
- 音源管理：「我的 → 音源」可独立启停各音源，至少保留一个启用源。

### 播放器

- 分 P 即章节：自动连播、上一章 / 下一章、章节面板（当前章居中、已听 ✓、时长展示）。
- 倍速播放：0.5x ~ 3.0x 共 11 档预设，自动记住上次倍速。
- 断点续播：退到后台、切章、退出应用均保存进度，历史精确到「第 N 章 MM:SS」。
- 睡眠定时：预设 10/15/30/45/60 分钟与 2 小时，支持自定义 1~720 分钟。
- 后台播放与锁屏控制：iOS 使用 `AVPlayer` + 系统媒体中心，Android 使用前台服务 + 系统媒体会话。
- 音频焦点：来电或其它应用播放时自动暂停，打断结束后自动续播；拔耳机自动暂停。
- 后续 5 章预缓存：播放当前章时后台预取，切章命中本地缓存；缓存上限 10 个文件 / 300 MB，超出淘汰最旧项。
- 取流容错：B 站提供镜像候选链，取流停滞或 TLS / 连接级失败时自动换源重试（最多 3 次），耗尽后才报错。

### 离线与缓存（Android）

- 单集缓存与多集批量缓存，开始后可离开页面，下载在后台继续。
- 通知栏实时显示正在缓存的集名与百分比，完成后自动消失。
- 下载队列落盘，App 被系统回收或手动划掉后，重启自动续传未完成项。
- 失败集单独列出原因并支持一键重试；缓存按作品原本的章节顺序展示。
- 「我的」页提供缓存清理：仅清理临时缓存（音频预取 / 封面 / 发现缓存），不触碰离线下载与收听记录。

### 其它

- 书架收藏、继续收听、最近收听，均显示整本书的进度百分比。
- 本地导入：m3u / 音频直链 / 本地文件路径（导入内容不参与搜索聚合）。
- 外观模式：跟随系统 / 浅色 / 深色。
- 检查更新：读取 GitHub Releases，弹窗列出全部下载源，可选镜像加速下载（ghfast.top / gh-proxy.com / ghproxy.net，原直链兜底）。
- 启动自动检测更新：冷启动静默检查（6 小时节流），发现新版本时「我的 → 检查更新」显示「有更新」徽标；失败静默降级不打扰。
- 独立免责声明页，双端文案一致。

---

## 音源

| 音源 | 标识 | 说明 |
| --- | --- | --- |
| 听友 FM | `tingyou` | 主源，JSON API 提供搜索、分类、章节与播放 |
| B 站 | `bili` | 以公开视频音频轨道为书源，支持镜像链取流与风控退避 |
| 悦听有声书 | `ytysxs` | v2.0.2 接入；搜索 / 分类走本地索引，详情 / 章节走公开页面 |
| 喜马拉雅 | `ximalaya` | v2.2.4 接入；revision 搜索 / 详情 / 章节 + baseInfo 播放地址解密，付费按授权状态提示 |
| 蜻蜓 FM | `wuyu_qingting` | v2.2.4 接入（唔语同款链路）；分类 / 搜索 / 章节 / 播放全链路，付费内容只提示不绕过 |

> v2.2.4 起旧蜻蜓标识 `qingting` 仅保留存量书架兼容，已从搜索、发现页、音源管理全部用户可选清单中隐藏。易听书（`yitingshu`）已于 v2.0.1 从双端完整移除；更早的 ting15 / ting08 / mekui / aikeu 等源亦已陆续下架。任何音源接入后必须同步进入发现页音源下拉（双端由 `SourceRegistry.discoverSources` 统一驱动）。付费章节一律拦截并打标，不做任何绕过。

---

## 下载与安装

前往 [Releases](https://github.com/tangxl00/tingshu/releases/latest) 下载最新版本。

### Android

- 安装包：`tingyou-android-release.apk`（arm64-v8a，约 26 MB）。
- 要求：Android 7.0+；包名 `dev.pages.tingyou`；已签名，安装包之间可覆盖升级。
- 应用内「我的 → 检查更新」可直接下载新版本，并可切换下载镜像解决国内直链慢或超时的问题。

### iOS

- 安装包：`TingYou-unsigned-<版本>-<build>.ipa`（未签名）。
- 要求：iOS 17.0+（SwiftData 依赖）；Bundle ID `com.tingyou.app.ios`。
- 未签名 IPA 无法直接安装，需自行用爱思助手 / AltStore / Sideloadly 等工具以**自己的 Apple ID** 签名；免费签名通常 7 天有效期，到期需重签（覆盖安装即可，无需卸载）。
- 网络策略：全禁明文 HTTP（`NSAllowsArbitraryLoads = false`），出站请求受域名白名单约束。

---

## 从源码构建

### Android（Flutter）

环境要求：Flutter 3.38.10（Dart 3.10.8+）、JDK 17、Android SDK。

```bash
cd android_app
flutter pub get
flutter build apk --release --split-per-abi
# 产物：build/app/outputs/flutter-apk/app-arm64-v8a-release.apk
```

签名说明：若配置 `android/key.properties` 则使用其中的证书签名，否则回退 debug 签名（仅用于本地验证）。

```properties
storePassword=你的密码
keyPassword=你的密码
keyAlias=你的别名
storeFile=release.jks
```

### iOS（SwiftUI）

环境要求：macOS 13+、Xcode 15.4+、`xcodegen`（`brew install xcodegen`）、iOS 17.0+ 真机或模拟器。

```bash
cd ios/tingshu
xcodegen generate
xcodebuild -project tingshu.xcodeproj \
           -scheme tingshu \
           -destination 'generic/platform=iOS' \
           -configuration Release \
           CODE_SIGNING_ALLOWED=NO \
           build

# 跑测试
xcodebuild -project tingshu.xcodeproj \
           -scheme tingshu \
           -destination 'platform=iOS Simulator,name=iPhone 16' \
           CODE_SIGNING_ALLOWED=NO \
           test
```

---

## 目录结构

```text
.
├── .github/workflows/
│   ├── android.yml          # Flutter 构建、单测、上传 APK、打 tag 发 Release
│   └── ios.yml              # xcodegen、构建、XCTest/UITest 门禁、打包未签名 IPA
├── android_app/             # Android 端（Flutter / Dart）
│   ├── lib/                 # core / data / models / player / services / pages / widgets
│   ├── android/             # 原生通道、签名配置
│   ├── assets/              # 图标、悦听本地索引
│   └── docs/                # 截图与文档
├── ios/tingshu/             # iOS 端（SwiftUI / Swift）
│   ├── tingshu/             # App / Models / Data / Network / Playback / Services / UI / Resources
│   ├── tingshuTests/        # XCTest 单元测试与源码级守卫测试
│   └── tingshuUITests/      # XCUITest 界面测试
└── tools/                   # 辅助脚本（图标生成等）
```

子项目另有独立文档：[Android 端说明](android_app/README.md) · [iOS 端说明](ios/tingshu/README.md)。

---

## 自动化测试与发布

- **iOS**：`xcodebuild test` 执行 XCTest 与 XCUITest，测试失败阻断 archive / package / artifact；归档后校验 Info.plist 关键键（后台音频、ATS、图标、启动屏、版本一致性），不满足即失败。
- **Android**：`flutter analyze` + release APK 构建，使用 `split-per-abi` 仅发布 arm64-v8a 包以控制体积。
- **发布**：推送 `v*` tag 触发双端工作流，自动创建 GitHub Release 并附上 APK 与未签名 IPA；App 内「检查更新」读取该 Release。
- **版本约定**：双端 marketing version 相同，末段十进制逐次累加；每次升版本/功能更新必须同步 README，版本号与功能描述以本次发布为准。

---

## 更新日志

- **v2.2.6**：接入**配置驱动的付费网关链路**（双端同步）。此前喜马拉雅/蜻蜓 FM 的收费章节直连站点官方接口，付费内容被主动拦截、无法播放；本版新增唔语付费网关客户端：网关地址/解析路径/请求方法/鉴权头/响应字段全部由云函数 `/latest` 的 `gateway` 配置下发，App 不写死端点（第三方网关改版只改配置、无需重发版）。付费章节优先走网关解析播放地址，网关未配置 / 未授权 / 失败一律回落原「到 App 内收听」提示，免费章节行为不变。新增 Bearer JWT 鉴权：支持 `tingshu://settoken?jwt=...` 深链写入（Android 原生 scheme + iOS onOpenURL）与「我的 → 网关鉴权 Token」手动粘贴；iOS 出站白名单在 fail-closed 前提下合并网关下发域。网关默认关闭，需抓包获取有效 token 并下发网关配置后生效。新增 Build95FeatureTests 双端守卫。
- **v2.2.5**：四项体验修复（双端同步）。① **启动不再主动弹更新弹窗**：冷启动 / 回前台仍静默检测，但只在「我的」Tab 显示红点、「检查更新」行显示「有更新」，由用户主动点击后才展开更新面板。② **修复蜻蜓 FM 章节打不开**：发现页分类接口的循环变量曾遮蔽音源参数，把接口 URL 写进专辑 source，导致进入详情后章节请求落入不支持的 URL（`-1002`）；现正确写入 `wuyu_qingting`。③ **喜马拉雅章节提速与错误文案修复**：章节列表改为「首页拿总数 → 并发分页」，单页失败不再拖垮整体，加载中断显示中文提示而非 `cancelled`；播放失败不再串出「B站取证」诊断（该标记仅用于 B站音源）。④ 音源管理「蜻蜓FM」不再显示「(唔语链路)」备注。新增 Build94FeatureTests 双端守卫。
- **v2.2.4**：双端接入「唔语」同款喜马拉雅与蜻蜓 FM 音源。喜马拉雅走 `revision/search`、`revision/album`、非 v1 `revision/album/getTracksList` 与带 `reqId` 的 `mobile-playpage/track/v3/baseInfo`，播放地址按 AES-128-ECB + PKCS7 解密；蜻蜓沿用已验证的 `search.qtfm.cn` / `webapi.qtfm.cn` 链路。原 `qingting` 入口从搜索、发现页、音源管理全部可选清单隐藏，仅保留存量书架兼容；新入口 `wuyu_qingting` 显示名仍为「蜻蜓FM」。双端注册表、发现分类、路由、播放、出站白名单（`ximalaya.com` / `xmcdn.com`）与守卫测试同步。新增 Build93FeatureTests。
- **v2.2.3**：修复启动/回前台自动检测更新的弹窗仍是旧样式——v2.2.1 只把「我的」页内面板改成读书三按钮，但冷启动与前台恢复弹出的系统级两按钮提示（iOS「暂不更新 / 去下载」、Android「稍后 / 立即更新」）漏改。现双端启动弹窗统一为读书式三按钮面板：版本对比行（当前 → 最新 · 日期）、更新说明、下载源列表 +「立即更新 / GitHub 备用直链 / 暂不更新」，「暂不更新」记忆与红点语义不变。新增 Build92FeatureTests 双端守卫。
- **v2.2.2**：音源配置化下发，避免今后换域再次导致音源不可用。新增单一配置源 `source_config.json`（主域 / fallback / 必需请求头 / 出站白名单），由 `tools/gen_source_config.py` 生成双端内置基线；云函数 `/latest` 附带同构 `source_config`，双端检查更新时顺带刷新并持久化到缓存。听友 FM 请求改为运行时按「主域 → fallback」顺序切换端点，并在本会话记忆可用端点；iOS 出站白名单改为「内置基线 ∪ 运行时配置」，fail-closed 语义不变（配置只来自固定云函数域、只放行已登记音源域）。今后站点换域只需改云函数配置并重新部署，已安装用户冷启动自动生效、无需更新 App；音频直链不走代理。新增 Build91FeatureTests 双端守卫。
- **v2.2.1**：检查更新设置全面对齐「读书」App 形式。数据源改为「自有中转优先 + GitHub 兜底、取较高版本」，中转滞后不再误判「已是最新」；「我的」页检查更新改为页内常驻面板，展示「当前版本 → 最新版本」、更新说明与三按钮（立即更新 / GitHub 备用直链 / 暂不更新），「暂不更新」记忆同版本不再主动弹窗，红点与面板同源。Android「立即更新」改为**应用内直接下载并安装 APK**（`tingyou/apk_installer` Channel + FileProvider，下载失败回退浏览器直链；Android 8+ 引导「安装未知应用」授权）；iOS 因 IPA 未签名仍跳直链自签。新增 6 小时音源巡检（v2.2.0）。
- **v2.2.0**：修复听友 FM 音源整体不可用——根因是站点主域由 `tingyou.fm` 迁至 `tingyoufm.com`，旧域已下线（502 / TLS 握手失败），而双端仍写死旧域。现双端 API 主域切至 `https://tingyoufm.com/listening-api/`；iOS 出站白名单补 `tingyoufm.com`（新 API 域）与 `fdhtbz.cn`（新音频直链域 `fmfm.fdhtbz.cn`），Android 补 `x-listening-timezone: Asia/Shanghai` 头（新域 play 接口必需，缺失返回 404）。封面域 `tingyou8.vip` 未变。新增 Build89FeatureTests 双端守卫，并新增每 6 小时音源健康巡检工作流。
- **v2.1.10**：修复 iOS 发现页听友 FM「加载失败：bad URL」——网络层偶发的 `URLError.badURL(-1000)` 此前未做文案映射、以英文原文透出且不在重试集合内；现映射为「网络异常，请重试或切换网络」并纳入一次应用层自动重试，双端同步实现。新增 Build88FeatureTests 双端守卫。
- **v2.1.9**：修复「打开 App 没有自动检测更新、必须手动点检查更新才提示」——根因是 6 小时节流把「新版本发布后的首次冷启动」直接跳过（用户 2.1.7 打开没提示、手动检查才弹 2.1.8）。现改为冷启动无条件请求云函数检查更新（自有服务、0.3s、无 GitHub 限流），节流仅保留给从后台恢复前台的场景（30 分钟短节流），双端同步实现。启动时与前台恢复发现新版本均主动弹窗 +「我的」Tab 红点。新增 Build87FeatureTests 双端守卫。
- **v2.1.8**：修复蜻蜓FM 书籍章节只显示 30 章——站点章节接口每页固定返回 30 条，此前双端 `chapters()` 只请求 `page_index=1`，431 集专辑仅显示前 30 章；现改为按站点 `total` 循环翻页拉取全量章节（含 100 页防御性上限），双端同步实现，章节序号跨页连续。附带修复 v2.1.7 因 `PlaybackManager.swift` 被写成 CRLF 行尾导致 Xcode 26 源码守卫测试批量失败的问题（已恢复 LF 并加行尾守卫）。新增 Build85FeatureTests 双端守卫。
- **v2.1.7**：修复 iOS 蜻蜓FM 付费章节的错误提示——此前付费章节的 `PaidError` 被交给 AVPlayer，改写成误导性的 `AVFoundationErrorDomain -11800`「播放失败」；现在解析层直接置入「《…》为蜻蜓FM付费内容，请到蜻蜓FM App 内收听」人话提示，不再拼装诊断文案。付费章节仍不可播放（需购买），不绕过站点付费墙；Android 端提示原本正确，无需改动。新增 Build84FeatureTests 双端守卫。
- **v2.1.6**：修复 iOS 端蜻蜓FM 封面不显示——封面图床 `pic.qtfm.cn` 与官方 JSON 接口 `webapi.qtfm.cn` 未加入出站域名白名单，导致 `CoverImageCache` 的 fail-closed 会话取消封面请求后静默回落占位图；现已放行 `qtfm.cn` 后缀域并补双端守卫断言（Android 端不受影响）。
- **v2.1.5**：修复蜻蜓FM 发现页分类拉取失败（三级数据源回退 + WAF 验证页识别）；启动自动检测更新改为主动弹窗提示，失败不再静默 6 小时；「我的」Tab 增加更新红点。
- **v2.1.4**：修复蜻蜓 FM 发现页分类拉取失败（`NSURLErrorDomain -1011`）——原移动端 SSR 分类页被 WAF 拦截，双端改用站点官方 JSON 分类接口，字段与内容不变。
- **v2.1.3**：发现页音源下拉补入蜻蜓 FM 并改为注册表统一驱动（新音源自动可选）；修复冷启动偶发「加载失败：cancelled」；修复启动自动检测更新未触发。
- **v2.1.2**：修复冷启动听友 FM 首次加载偶发失败（双端重试与等待机制）。
- **v2.1.1**：新增启动静默检测更新与「有更新」徽标。
- **v2.1.0**：接入蜻蜓 FM（含收费内容提示）。
- **v2.0.12**：热播 Tab 四榜（热播 / 上升 / 完本 / 追更）。
- **v2.0.11**：热播独立 Tab，移除书签。
- **v2.0.10**：连续听书天数、时间戳书签、详情页相关推荐、热度与分类榜单、搜索发现页、定时淡出、桌面小组件 / 锁屏快捷入口。

---

## 免责声明

1. 本应用为第三方个人开发的播放工具，与相关平台官方无任何关联，不代表、也不受官方授权或认可。
2. 应用内所有音频、封面、文字等内容均来自第三方平台的公开链接，版权归原作者及相关权利人所有。本应用不存储、不修改、不二次分发任何内容。
3. 内容仅供个人学习、研究与试听交流使用，请勿用于任何商业用途；请勿下载、录制或传播相关内容。
4. 请在试听后支持正版：如喜欢某部作品，建议前往官方平台购买、订阅或支持作者。
5. 若权利人认为本应用侵犯其合法权益，请告知开发者，我们将在核实后及时处理（包括但不限于移除相关入口）。
6. 因使用本应用产生的任何直接或间接后果，由使用者自行承担。

---

## 协议

[MIT](android_app/LICENSE)

## 致谢

参考与借鉴了以下开源项目的思路：PiliPlus、biu、bbplayer、bili-music、BiliPai 等。
