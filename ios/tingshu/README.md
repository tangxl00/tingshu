# 听书 iOS（v1.4.4 · com.tingyou.app.ios）

iOS 原生 SwiftUI 移植版，与安卓 v1.3.3（com.tingyou.app）功能对齐。沙箱内仅完成源码编写，编译与测试由 GitHub Actions macOS runner 执行。

> **版本状态（以本节为准）**：当前版本 **2.3.1 (build 100)**。本文件下方 §1–§10 写于 v1.3.3/build 27 时期，其中版本号、测试数量、音源清单等历史口径已过时；§11 及之后各 build 章节按时间追加，记录了后续变更。**凡与本节冲突之处，以本节及 `ios/tingshu/project.yml`、`Info.plist` 为准。**
>
> - 真实版本号：`project.yml` 的 `MARKETING_VERSION: 1.4.4` / `CURRENT_PROJECT_VERSION: 59`，CI 打包产物名由归档 Info.plist 动态生成（`TingYou-unsigned-1.4.4-59.ipa`），不再硬编码。
> - 在役音源：听友 FM（tingyou）、B 站（bili）、易听书（yitingshu）。ting15 / ting08 / ting59 / mekui / aikeu / 悦听（ytysxs）已陆续下架，§7 中的相关描述为历史状态。
> - 测试规模：38 个单测文件 / 46 个 XCTestCase 类 / 358 个 `func test`，另有 2 个 UI 测试文件 / 10 个 UI 用例（以源码 grep 实数为准，§8 的计数已过时；云同步功能移除后同步删除 31 个相关用例）。

## 1. 关键信息

- **Bundle ID**：`com.tingyou.app.ios`
- **CFBundleShortVersionString**：`1.4.4`（历史文档中的 1.3.3 已过时）
- **CFBundleVersion**：`59`（历史文档中的 27 已过时）
- **最低系统**：iOS 17.0（SwiftData 依赖）
- **签名状态**：**未签名**——本仓库与 CI 产物均不签名，需用户自行用爱思助手 / AltStore / Sideloadly 免费自签安装（7 天需重签）
- **ATS**：全禁明文 HTTP（`NSAllowsArbitraryLoads = false`）
- **后台播放**：`UIBackgroundModes = audio`
- **出站 TLS 校验**：URLSession delegate 注入 27 张内置锚点 + 域名白名单 fail-closed。信任模型为"系统信任库 ∪ 内置锚点"，**并非严格证书 pinning**（见 §6）

## 2. 目录结构

```
ios/tingshu/
├── project.yml                     # xcodegen 配置（CI 中生成 .xcodeproj；info.properties 显式声明 plist 全部关键键，防 xcodegen 重写丢键）
├── README.md
├── .github/workflows/ios.yml       # GitHub Actions macOS 构建/测试/archive/打包 + plist 关键键验证
├── .gitignore
├── tingshu/                        # 主应用源码
│   ├── Info.plist
│   ├── App/                        # 入口、依赖容器（AppContainer 统一持有 SourceRouter / KeychainTokenStore / PlaybackManager）
│   ├── Models/                     # 领域模型（Album / Chapter / Filters）
│   ├── Data/                       # SwiftData 实体 + DataStore（UserDefaults/Keychain）
│   ├── Network/                    # APIClient（502/503/504 重试）+ 27张锚点证书 pinning + 域名白名单 + TingYou API DTO
│   ├── Playback/                   # AVPlayer + 锁屏控制 + 睡眠定时 + 跳过设置 + AVAssetResourceLoaderDelegate 直链解析
│   ├── Services/                   # SourceRegistry / SourceRouter / PlaybackRepository / MsrcHtml / MsrcAdapter / YtysxsAdapter / MekuiAdapter / KeychainTokenStore / 导入组织器
│   ├── UI/                         # SwiftUI 视图（含 YtysxsVerifyWebView 反爬人工验证容器）
│   ├── Utils/                      # 工具（分页 / 诊断日志 / 扩展）
│   └── Resources/Certs/            # 27 张 .pem 锚点证书
└── tingshuTests/                   # XCTest（当前：38 文件 / 46 类 / 358 个 func test，见 §8）
```

## 3. 本地构建

### 依赖
- macOS 13+（推荐 14+）
- Xcode 15.4+（Xcode 15.0/15.1 也可，但 macOS-14 runner 用 15.4）
- [xcodegen](https://github.com/yonaskolb/XcodeGen)：`brew install xcodegen`

### 编译运行

```bash
cd ios/tingshu
xcodegen generate               # 生成 tingshu.xcodeproj（会按 project.yml 的 info.properties 重写 Info.plist）
xcodebuild -project tingshu.xcodeproj \
           -scheme tingshu \
           -destination 'generic/platform=iOS' \
           -configuration Release \
           CODE_SIGNING_ALLOWED=NO \
           build
```

### 跑测试

```bash
xcodebuild -project tingshu.xcodeproj \
           -scheme tingshu \
           -destination 'platform=iOS Simulator,name=iPhone 15' \
           CODE_SIGNING_ALLOWED=NO \
           test
```

## 4. GitHub Actions CI

`.github/workflows/ios.yml` 在以下时机触发：
- push 到 `main`
- 打 `v*` tag
- PR
- 手动 `workflow_dispatch`

CI 步骤：
1. `macos-15` runner + 自动选择最新的 Xcode（以 `.github/workflows/ios.yml` 为准）
2. `xcodegen generate` 生成 `.xcodeproj`
3. `xcodebuild build` 编译
4. `xcodebuild test` 跑 XCTest（当前共 358 个单测函数 + 10 个 UI 用例；测试失败将阻断出包）
5. `xcodebuild archive` 产出未签名 `.xcarchive`
6. **`plutil` 验证 archive 产物 Info.plist**：`UIBackgroundModes` 必含 `audio`、`NSAppTransportSecurity.NSAllowsArbitraryLoads` 必须为 `false`、`CFBundleIconName`/`UILaunchScreen`/`Assets.car` 存在，并校验产物版本与 `project.yml` 一致，缺失或漂移即 CI 失败
7. 把 `tingshu.app` 按 `Payload/` 结构打包为未签名 `.ipa`（文件名由产物 Info.plist 动态生成，如 `TingYou-unsigned-1.4.4-59.ipa`），作为 artifact 上传

## 5. 自签安装（iPhone 用户）

> iOS 16+ 系统已开放第三方应用商店通道，但 7 天签名仍存在；本节步骤以爱思助手为例，AltStore / Sideloadly 流程类似。

### 准备
- iPhone（iOS 16+）
- USB 数据线
- 电脑（Windows / macOS）
- 爱思助手（[i4.cn](https://www.i4.cn)）最新版

### 步骤

1. **下载未签名 .app**
   - 进入本仓库的 GitHub Actions 页面，选择最近一次绿构建
   - 在页面底部 Artifacts 区下载 `TingYou-unsigned-<sha>.zip`
   - 解压得到 `tingshu.app`

2. **在爱思助手中转成 .ipa**
   - 打开爱思助手 → 工具箱 → IPA 签名
   - 选择 "导入未签名 .app"，选 `tingshu.app`
   - 选择 "Apple ID 签名"（输入你自己的 Apple ID，**不要使用他人账号**）
   - 点击 "开始签名"，爱思助手会输出 `TingYou.ipa`

3. **安装到 iPhone**
   - 用 USB 连接 iPhone 到电脑
   - 爱思助手 → 我的设备 → 应用游戏 → 导入安装 → 选择 `TingYou.ipa`
   - 等待安装完成

4. **首次启动信任**
   - iPhone → 设置 → 通用 → VPN 与设备管理
   - 找到刚安装的应用（开发者名称是你的 Apple ID），点击 "信任"

5. **7 天后重签**
   - 爱思助手会推送提醒
   - 重新执行步骤 2-3 即可（无需删除原应用，直接覆盖安装）

### AltStore 方案（更自动化）

1. iPhone 安装 AltStore（需在电脑端配合 AltServer）
2. AltStore → "我的应用" → 右下角 "+" → 选中 .ipa
3. AltStore 会在签名过期前自动续签（需保持 iPhone 与电脑在同一 WiFi）

## 6. 出站 TLS 校验与域名白名单

iOS 没有 Android network-security-config 等价物，本项目通过 `URLSession` 的 `urlSession(_:didReceive:completionHandler:)` 做出站校验：锚点证书打包在 `tingshu/Resources/Certs/*.pem`，运行时由 `PinningURLSessionDelegate` 加载到 `[SecCertificate]` 数组，对所有出站请求调用 `SecTrustEvaluateWithError`。

**信任模型（易被误解，务必按代码理解）**：代码调用 `SecTrustSetAnchorCertificates(t, anchors)` 注入内置锚点，但随后 `SecTrustSetAnchorCertificatesOnly(t, false)`——即信任根为"**系统信任库 ∪ 内置锚点**"。因此这**不是严格证书 pinning**：任何系统信任的 CA 签发的证书，只要域名在白名单内且链校验通过，同样放行。内置 27 张锚点的实际作用是补齐部分站点在系统信任库中缺失的信任路径，而非把对端证书锁定到固定公钥。此前文档称"强制校验、不依赖系统信任库"的描述与代码不符，已更正。

真正限制出站面的是**域名白名单 fail-closed**（对等安卓 `includeSubdomains` 语义，定义于 `PinnedDomainAllowlist`，与代码一致）：

- **后缀域**（匹配自身与任意子域）：`tingyou.fm`（旧域保留兼容）、`tingyoufm.com`（v2.2.0 听友FM 新 API 主域）、`tingyou8.vip`、`fdhtbz.cn`（v2.2.0 听友FM 新音频直链域）、`guoguo.org.cn`、`kuwo.cn`、`ctyun.cn`、`bilibili.com`、`b23.tv`、`bilivideo.com`、`biliapi.net`、`akamaized.net`、`hdslb.com`
- **精确域**（仅匹配自身）：`file.hgeuz.cn`、`imge.kugou.com`（已下架源的易听书 / xmcdn 域随 v2.0.1 同步清理，勿再列入）

白名单之外的 host 直接取消连接（`cancelAuthenticationChallenge`），大小写不敏感；后缀匹配要求域名边界（`eviltingyou.fm` 不匹配 `.tingyou.fm`）。清单由 build 51 清理了已下架源（ting15 / ting08 / mekui / aikeu / 悦听 / shuyinfm OSS），并由 `RetryAndPinningTests` 锁定。

**v2.2.2 起**：有效白名单 = 上述内置基线 ∪ 云函数 `/latest` 下发的 `source_config.allowedHosts`（持久化于 `SourceConfigStore`）。运行时配置只来自固定云函数域、经 HTTPS + 内置锚点校验，只放行已登记音源域；配置缺失/损坏时回落内置基线，fail-closed 语义不变。听友 FM 端点（主域 / fallback）同样由该配置驱动，换域只需改云函数配置并重新部署，已安装用户冷启动自动生效。音频直链不走代理。

锚点覆盖当前在役出站域：听友 FM（tingyou.fm 旧域 / tingyoufm.com 新主域 / tingyou8.vip / fdhtbz.cn 新音频域 / guoguo.org.cn 旧音频域）、B 站（bilibili.com / bilivideo.com / hdslb.com 等）、易听书（yitingshu.com / xmcdn.com）、封面与音频 CDN（kugou / kuwo / ctyun 等）。云同步网关已随该功能一并移除。

> **已知安全边界**：当前为非严格 pinning，无法防御"系统信任 CA 被滥用签发白名单域名证书"的场景。若需升级为严格 pinning（`SecTrustSetAnchorCertificatesOnly(t, true)` 或 SPKI 指纹校验），须先审计全部在役音源 / CDN / 云函数的证书链根 CA 是否都在内置锚点内，否则会造成大范围播放失败。该项作为独立评估，未纳入本次改动。

## 7. 功能对照（与安卓 v1.3.3）

| # | 功能 | 状态 | 说明 |
|---|------|------|------|
| a | 书架（含菜单） | ✅ | SwiftUI `ShelfScreen`，收藏/历史/导入分 Tab |
| b | 发现页 | ✅ | `DiscoverScreen`；build 22：浏览固定主源听友FM（对齐安卓 LibraryScreen，移除音源切换菜单与 `discover_selected_source` 持久化），二级分类折叠默认收起（仅听友FM 分类）保留自 build 21；搜索框历史记忆（去重置顶上限 20）保留；复用容器内 `APIClient`（`DiscoverViewModel.attach` 幂等注入）；build 24：loadMore 失败置轻量反馈态（列表尾部「加载更多失败 + 重试」入口，不弹窗打断、不清空已加载列表，成功后自动清除）；磁盘缓存 init 一次性清理多源时代孤儿键文件（仅保留 `tingyou|` 前缀，防缓存目录膨胀）；build 27：搜索历史展示 + 提交即记录——空关键词显示「最近搜索」区块（条目点填即搜、单条删除、一键清空；SearchScreen 为不可达死代码，历史此前只写不读），提交搜索即记（非空即记，不依赖结果成败——被反爬拦截/全源失败的词同样落库）；搜索状态更新全路径 @MainActor |
| c | 我的页 | ✅ | `MineScreen`，含音源管理入口、听书时长统计、设置 |
| d | 播放器 | ✅ | `AVPlayer` + `MPNowPlayingInfoCenter` + `MPRemoteCommandCenter`，后台/锁屏控制/倍速/进度/睡眠定时/片头片尾跳过；播放直链经 `AVAssetResourceLoaderDelegate` 接管 `tingyou-chapter://` 占位 URI 惰性解析（`PlaybackRepository` 按源路由真实地址），不再把占位 URI 直接喂给 `AVPlayerItem`；build 21：定时/设置弹窗补挂（`.sheet` 复用 applySleepTimer 三模式 + 播放模式三档顺序/单曲循环/列表循环，chapterFinishedAction 纯函数决策）、分享改 SwiftUI 原生 `ShareLink`；build 22：倍速弹层 `SpeedSheet.select` 先写 Binding 再回调，修复选择后 `pm.speed` 不生效的死控件问题；build 23：弹窗呈现机制重构——同一视图链四个 `.sheet(isPresented:)` 合并为单枚举驱动的 `.sheet(item:)`（SwiftUI 已知限制：同视图多 sheet 只有最后挂载的可靠生效，build 22 真机表现为倍速/章节弹窗点不出），四个按钮 action 改 `activeSheet = .speed/.chapters/.sleepTimer/.settings`；build 25（对齐安卓 v1.3.0 item 8）：片头/片尾跳过——设置面板新增两行时长选择器（Slider 0–300 每 5 秒一档、0 显示「关闭」），按书（src+albumId）持久化；片头在起播位置应用（恢复播放保留上次进度不被覆盖）、片尾由 1s 进度观察检测剩余时长切下一章（与自动连播同入口，末章不越界）；速度按钮补 `.pressable` 按压反馈；build 26（倍速真机隔离设计）：弹窗内容闭包改为呈现时非可选捕获 pm（原 `pm?.xxx` 可选链在 pm 为 nil 时静默无操作，与真机「面板正常但选择无效」现象吻合，静态审查无法区分），pm 为 nil 时弹窗显示诊断视图直接定位；SpeedSheet 选择后延迟 0.6s 关闭并常驻显示「当前：Xx」——面板值变而主界面不变 = 视图刷新断裂，面板值也不变 = 写入未执行；build 27（倍速间歇性失效加固）：统一 applyRate() 速率重放入口——speed setter / play / 条目 readyToPlay / 音频会话中断结束（shouldResumeAfterInterruption 纯函数决策）全部重放当前 speed（暂停态 guard 不起播）；设置面板删除播放模式分区（仅保留片头/片尾跳过） |
| e | 多音源 | ✅ | 搜索/详情/章节/播放四链路全部真实路由：tingyou（JSON API）、ting15 / ting08（`MsrcAdapter`：HTML 解析 + 两步 token，付费 -1 打标、频控 -2 退避 [3s, 8s]）、悦听（`YtysxsAdapter`：WordPress + AudioIgniter，直链白名单自检）、书音FM（`MekuiAdapter`：ecmsapi + wapseries MD5 签名，黄金值测试锁定）；`AlbumScreen` 章节列表按 `album.source` 路由加载并支持点击播放；build 22：搜索改为全部启用音源聚合（`AggregateSearcher` 固定序、失败源名透出，`SearchScreen` 移除单源切换菜单，对齐安卓 SearchViewModel）；build 24：聚合搜索 `withTaskGroup` 并行请求全部启用源（结果仍按固定序拼接、失败收名/allFailed/悦听 antibot 语义不变，最坏耗时 ≈ 最慢单源而非各源求和） |
| f | 悦听反爬 | ✅ | `YtysxsVerifyWebView`（WKWebView 容器）人工验证流程完整落地：命中反爬特征抛 `AntibotException` → 弹验证页 → `httpCookieStore` 捕获 `be_captcha_token` → `KeychainTokenStore`（kSecClassGenericPassword，SecItemAdd/CopyMatching/Delete）持久化 24h → 验证完成自动重试原搜索；后续请求自动携带 Cookie。不自动破解验证码 |
| g | 502/503/504 重试 | ✅ | `APIClient.execute` 统一重试入口：Msrc 1 次 / 1.5s（与安卓 MsrcHttp 一致）、Mekui 2 次 / [2.5s, 8s]（与安卓 MekuiHttp 一致）；非 200 且不可重试直接失败。端到端行为由 stub URLProtocol 测试锁定；build 22 r2：新增连接级错误自动重试——URLError 的 -1005/-1001/-1004/-1009 四类连接错误固定最多 2 次重试（共 3 次尝试）、退避 0.5s/1s，其余错误不重试；耗尽后报「网络连接中断（已自动重试仍失败），请检查网络后重试」（真机「The network connection was lost.」路径被断的对策）；build 24：连接错误集补入 -1003 cannotFindHost / -1006 dnsLookupFailed（DNS 瞬时错误同样自动重试，共六类，退避与上限不变） |
| h | 导入功能 | ✅ | m3u / 直链 / 本地文件路径，https-only 校验，自然排序，书名建议 |
| i | 音源开关持久化 | ✅ | `SourceManageScreen` 开关写入 `SourceEnabledStore`（UserDefaults `source_enabled_` 前缀），重启后保持；build 22：开关真正控制搜索聚合范围（`AggregateSearcher` 读 `enabledSearchSources()`，搜索页/发现页共用），关最后一个启用搜索源时拒绝并提示「至少保留一个音源」（对齐安卓 toggleSource），「导入」不参与搜索聚合、行内标注 |
| j | 启动自动恢复上次播放 | ✅ | build 21：启动读最新 `HistoryModel`，`HistoryResumePlanner` 重建队列后 `prepareQueue` 载入迷你播放条（上次进度），**不自动出声**，用户点播放才播；无历史则维持首启现状 |

## 8. 测试对账

- **安卓基线**：276 条 `@Test`（43 个测试类）
- **iOS 现有（云同步移除后，以源码 grep 实数为准）**：**38 个单测文件 / 46 个 XCTestCase 类 / 358 个 `func test`**，另有 `tingshuUITests` 下 2 个文件 / 10 个 UI 用例。核对命令：`ls tingshuTests/*.swift | wc -l`、`grep -rhE 'final class .*XCTestCase' tingshuTests/*.swift | wc -l`、`grep -rhE 'func test' tingshuTests/*.swift | wc -l`。下方各 build 的分项计数是当时的历史快照，累加不等于当前总数，仅供追溯；新增测试以各 build 章节的 `BuildNN*Tests.swift` 为准。原"208 条 / 22 文件 / 30 类"口径已过时。以下为历史分项清单：
  - `Build21FeedbackTests`：20 条（build 21 · 反馈 1：播放模式决策纯函数 6 + 持久化 1 + 展示名唯一 1；反馈 2：HTML 实体解码 6 含 parseSearch 出口黄金样本 + charset 解码 6 含 GBK 黄金字节流）
  - `Build22AlignmentTests`：13 条（build 22 · 倍速：SpeedSheet select 写 Binding 后 speed 实际变化 2；聚合搜索：启用集过滤+固定序 1 / 关一个源少一个源结果 1 / 失败源名透出 1 / 悦听 antibot 关键词透传 1 / 仅剩单源全败 allFailed 1 / searchSources 不含导入 1；音源开关守卫：最后一个源不可关 1 / 重开后可关 1 / 导入不受保护 1 / toggleSource 翻转 1；build 24 并行化：并行执行下结果仍固定序且总耗时 < 0.55s·串行需 1.0s 1）
  - `CoverImageCacheTests`：9 条（build 19：封面会话挂 PinningURLSessionDelegate 断言 / 封面图源域名白名单互检 / 非白名单 host fail-closed·取图拒 nil / 防盗链 Referer 设置与省略 / 请求 URL 保全；build 20 必修 1：同一 guoguo URL 按 ting15/ting08 源各带准确 referer）
  - `DiscoverCacheTests`：8 条（build 18：发现页预加载缓存命中 / 磁盘缓存失效 / 预取调度；build 20 必修 6：中间态等待改 expectation；build 24：loadMore 失败置反馈态且不清列表 1 / 失败后重试页码回退·成功恢复 1 / 磁盘缓存孤儿键 init 清理 1）
  - `DiscoverAndHistoryTests`：22 条（build 21 · 反馈 7：搜索历史保存/去重置顶/上限 20/单删/清空 6；反馈 4/6：发现页目录 7 含各源分类清单与 URL 注入拒绝 + 分类页解析黄金样本 3 + 多源路由/不支持源/翻页/失败回退 5；反馈 3：启动恢复不出声 1）
  - `DtoMappingTests`：8 条（snake_case JSON → DTO → 领域模型）
  - `HistoryAndFavoriteTests`：6 条（build 18：历史 upsert / 收藏增删查幂等；build 19：P1-1 同源收藏两本书均落库 / P1-2 乱序写历史最终为新章节且写入串行）
  - `HistoryResumeTests`：6 条（build 20 必修 2：恢复播放重建完整队列·定位 index/chapterId/标题/夹取 / 拉取失败与空列表降级单章 / locate 纯函数匹配优先级）
  - `ImportOrganizerTests`：14 条（自然排序 / 章节标题 / 书名建议 / 直链 / m3u 解析）
  - `ImportServiceTests`：3 条（build 20 必修 3：两本导入书均落库且 id 递增互异 / 章节挂正确 bookId / 空链接建书 0 章）
  - `KeychainTokenStoreTests`：9 条（token 过期边界纯函数 / Keychain 存取闭环 / 过期自清理 / Cookie 头格式 / 24h 默认 Max-Age）
  - `MekuiAdapterTests`：8 条（wapseries MD5 签名黄金值 ×2 / 详情解析黄金样本 / 付费打标 / 缺章节降级）
  - `MsrcHtmlTests`：17 条（ting15 / ting08 搜索解析黄金样本 / 详情解析 / 两步 token 播放页 meta / 播放响应 BOM·status 双形态·-1 付费·-2 频控 / encodeUriComponent %20 语义与 ASCII 白名单）
  - `PlayUriTests`：5 条（占位 URI 构建 / 解析 / 旧 URI 兼容 / 非 ASCII URL 归一化）
  - `PlayerSheetPresentationTests`：3 条（build 23 · 弹窗机制重构：PlayerSheet 四 case 的 id 返回自身 / 四 id 互异且 switch 槽位唯一不新增不遗漏 / Equatable 同 case 等不同 case 不等——sheet(item:) 呈现触发依赖这两项契约；运行时呈现行为以真机/CI 为准，不硬凑 UI 测试）
  - `RetryAndPinningTests`：22 条（可重试状态码判定 / 安卓基线重试参数 / stub URLProtocol 端到端重试 3 条 / 域名白名单后缀·精确·大小写·fail-closed 5 条；build 20 必修 5：传输层错误重试退避阶梯 / 重试前必须等待 / 首发成功零延迟；build 22 r2：连接级错误集合恰为六类（build 24 补入 -1003/-1006）且非 URLError 不重试 / 连接被断重试后成功 / 连续 3 次连接失败报升级文案 / 非连接级错误（取消）不重试）
  - `ShelfMappingTests`：3 条（build 18：书架领域模型 → SwiftData 实体映射）
  - `SkipSettingsTests`：7 条（build 25 · 对齐安卓 v1.3.0 item 8：起播位置决策纯函数 2 含恢复进度优先 / prepareQueue 集成断言起播历史位置含片头秒 1 / 片尾判定边界 1 含恰好等于与末尾不触发 / 末章切章不越界 1 / 按书持久化隔离与写入 clamp 600 1 / 设置入口写当前书与换书刷新 1）
  - `Build27Tests`：4 条（build 27 · 倍速加固：音频会话中断恢复决策纯函数 3——结束+建议恢复/开始/结束无建议；搜索历史提交即记录语义 1——三种成败的词一视同仁）
  - `SleepTimerTests`：5 条（build 20 必修 4：定点睡眠目标时刻今天/顺延明天/恰好等于/午夜边界 / applySleepTimer 接线）
  - `SourceRegistryTests`：6 条（源注册表 / fetch·img·audio 白名单互检）
  - `ThemeStoreTests`：4 条（build 18：外观主题持久化与跟随系统）
  - `YtysxsAdapterTests`：10 条（反爬特征全关键词 / 搜索·详情·曲目解析黄金样本 / 直链白名单自检）

- **未移植**（典型原因）：
  - UI 布局测试（`ShelfLayoutTest`、`PlayerLayoutSpecTest` 等）—— iOS 用 SwiftUI，UI 测试需用 XCUITest 重建，属另一类工程；
  - Media3 / ExoPlayer 集成测试（`PlayerNotificationTest` 等）—— iOS 走 AVPlayer，平台 API 完全不同；
  - Room 迁移测试（`MigrationV1V2Test` 等）—— iOS 走 SwiftData，无版本迁移基线；
  - Android `network_security_config` 的 DOM/锚点对账测试（`CertAnchorTest`、`MsrcCertAnchorTest`）—— iOS 走 `URLSession` delegate + `SecTrust`，验证模型不同；本项目以 `PinningURLSessionDelegate` 加载 27 张 PEM 实现等价功能，域名清单由 `RetryAndPinningTests` 锁定，证书清单与 `network_security_config.xml` 的一致性由人工复核；
  - NetDiag / TlsDiag 端到端测试（`NetDiagTest`、`TlsDiagTest`）——依赖 Android TLS 栈与设备 API，iOS 无对应；运行时仍保留诊断日志（`DiagLog.swift`）。

- **测试执行口径**：全部测试在 CI（macOS runner）的 `xcodebuild test` 步骤执行，且自本次改动起**测试失败会阻断出包**（移除了此前的 `continue-on-error: true`）；**不包含**对真实音源站点的网络调用（全部为离线纯函数 / stub 注入），真实站点连通性与反爬时效属运行时人工验收范围，不在自动化测试承诺内。原"91 条"口径已过时。

## 9. 已知缺口与风险

1. **未签名**：所有产物无 Apple Developer 签名，每 7 天需用户自签重装。
2. **音频缓存**：安卓版用 ExoPlayer `CacheDataSource` 实现音频数据磁盘预缓存；iOS 至今**仍未实现音频数据磁盘缓存**（`AVPlayerItem` 每次重新下载）。build 58 新增的是"直链解析结果缓存"（带解析时刻，B 站签名直链 10 分钟 TTL），属元数据层，不要与音频数据缓存混淆。
3. **听书时长统计**：已实现基础累加，缺少与安卓一致的"日活/周活"维度。
4. **重试范围**：HTTP 502/503/504 按源基线重试（Msrc 1 次、Mekui 2 次）；另覆盖六类连接级 `URLError`（`APIClient.connectionErrorCodes`：-1005 连接丢失 / -1001 超时 / -1004 无法连接 / -1009 无网络 / -1003 找不到主机 / -1006 DNS 失败），最多 2 次退避重试。原描述"连接超时等传输层错误不重试"已过时。B 站另有镜像链重试（watchdog 停滞 + TLS/network 失败，预算 3 次），详见 §11、§12。
5. **悦听反爬依赖人工验证**：验证码由用户在 WKWebView 内人工完成（设计如此，不自动破解）；站点验证页结构变化时需更新 `YtysxsVerifyWebView` 的捕获逻辑。
6. **SwiftData 迁移**：当前未声明版本化 `VersionedSchema`，后续需要按安卓 v1→v4 的迁移路径补全。
7. **多源付费内容**：ting15/ting08/-1、mekui ispass/积分等付费章节一律拦截并打标（`PaidChapterRegistry`），不做任何绕过。

## 10. 许可证

本项目仅作安卓 v1.3.3 的功能等价移植，源码供学习/个人使用。音源站点的版权与合法性由用户自行评估。

## 11. build 48 变更说明（v1.4.4 · CFBundleVersion 48）

本 build 合并四项需求：三条 UI 改造（需求 1/2/3）+ 一条 B 站取流超时修复（需求 4）。

### 11.1 需求 1 · 历史搜索「全部显示 + 聚焦才显示」

**改造前**：历史搜索区在 `keyword.isEmpty` 时常驻可见，且条目超过 8 条时被截断（自然高度上限 8 条 / `ScrollView` 固定 160pt）。

**改造后**：

- 历史区改为**聚焦门卫**：只有「搜索框处于聚焦态 **且** 关键字为空」时才渲染；一旦失焦或开始输入即整体隐藏。
- 移除全部截断逻辑：条目数量不再设上限，列表改为 `LazyVGrid` 换行自然铺开，长词整体换行、不省略。

**交互完整描述**：进入发现页 → 历史区默认隐藏 → 点击顶部搜索框（键盘弹起）→ 历史记录以换行网格全部展开显示，条数不限 → 点击任意一条历史词 → 立刻发起搜索并显示结果 → 点击搜索框外任意区域失焦 → 历史区收起隐藏；已输入关键字时历史区始终不显示。

**焦点隔离（build 41 回归防线）**：`@FocusState` 的**读写全部收敛到两个叶子视图**——`DiscoverSearchField`（持有焦点绑定）与 `DiscoverHistoryGate`（持有显隐判定）。`DiscoverScreen.body` 自身**只写不读**焦点态，焦点翻转的重渲染范围止于叶子，不会波及书库 `List` 的行激活，从根上避免 build 41 真机回归「聚焦后点书无反应」。回归守卫：UI 测试用例 A/B/H（`DiscoverNavigationUITests`）真实点击验证。

### 11.2 需求 2 · 删除发现页「分类：热门推荐」折叠按钮，改为常驻标签栏

- 删除「分类：热门推荐」入口按钮及其展开态交互代码（`DisclosureGroup` / `categoryExpanded` / `「分类：」` 文案全部移除，无死代码残留）。
- 改为**常驻横向滚动标签栏**：沿用原展开态蓝框样式——选中项粗体 + 主色，未选中项次级色；当前书源的分类恒驻显示，无需点击展开。
- 切换音源后标签栏立即刷新为新书源的分类，并自动选中新书源的默认分类。

### 11.3 需求 3 · 删除书架页「导入」tab

- 移除书架页的「导入」tab 及其空状态页（「暂无导入书籍」）视图代码，仅保留「收藏 / 历史」两个 tab。
- **边界说明**：按字面最小范围执行——外部导入入口（`Menu` 中的本地导入 / 网页导入）与 `ImportedBookModel` 数据层**保留**；导入进来的书籍仍会出现在收藏/历史中，只是不再有独立的「导入」分类页。

### 11.4 需求 4 · B 站取流超时修复（镜像自动重试 + watchdog 二分判定）

**真机现象**：《择日飞升》（玄幻/仙侠/多人小说剧，X 1-5，总时长 49:38）进度卡在 00:05，诊断红字：

```
加载超时，请重试 [诊断]
B站取证：截图反馈此段
取流超时·20秒内条目未就绪（缓冲挂起，AVFoundation 未报 .failed）
play · HTTP 206 video/mp4 @ upos-sz-estgcos.bilivideo.com
```

**根因结论（三层定位）**：

1. **HTTP 层正常，b47 未回退**：`HTTP 206` + `Content-Type: video/mp4` 正确，该节点走的正是 b47 的「正确类型透传」路径，未退化为 `application/octet-stream`；Referer / Range 注入（`applyBiliCdnHeaders`）与 `rewrittenBiliContentType` / `sniffedBiliMp4Mime` 全部在位，本次修复未触碰。
2. **真实触发点是本地 watchdog 20s 兜底**：AVFoundation 侧**既不报 `.failed` 也不就绪**，属「慢 / 挂起」形态，与此前「秒败 Cannot Open」是不同层的问题——故障不在代理层的类型改写，而在**所选镜像节点吞吐过慢 + 本地超时判定过粗**。
3. **判定过粗**：原 watchdog 一律「20s 未就绪 ⇒ 掐断报错」，没有区分「完全没数据」与「数据在缓慢到达」，把**可恢复的缓冲**误判为失败。

**修复方案（三部分）**：

- **① 镜像候选链 + 自动换源重试**：B 站 play 接口的响应通常带多个镜像（`backup_url`）。resolve 阶段一次性取回**候选链**——`getPlayUrlCandidates` → `audioStreamUrlCandidates` → `extractPlayableUrlCandidates` → `selectStreamUrlCandidates`（`baseUrl` + `base_url` + `backupUrls`，经 `isAllowedStreamUrl` 白名单过滤并去重，**主选恒居首位**）。主选照旧入 `resolvedPlayUrls` 缓存服务，其余镜像存 `mirrorCandidates`（`mirrorLock` 保护）。watchdog 触发时 `takeNextMirrorCandidate()` 在锁内原子「出队 + 计数」，上限 `mirrorRetryLimit = 3`；换源方式为 `storeResolved(key:uri, url:next)` 把缓存重定向到新镜像 + `loadCurrentChapter(autoPlay:true, keepMirrorChain:true)` 重建 `AVPlayerItem`（**同一 `loadingRequest` 只能 `finishLoading` 一次，故不能在原请求上换 URL**）。镜像链耗尽才向用户报错。
- **② watchdog 二分判定**：`ProxyStreamSessionDelegate` 累计 `forwardedBytesTotal`（**只计偏移对齐丢弃后的净 respond 字节**）。watchdog 到点采样增量，与基线比对，增量 ≥ `streamProgressFloorBytes`（16 KB，约 fMP4 init segment 量级）判为 `.progressing` → **延长观察 20s**（更新基线、`watchdogExtensions += 1`），不掐可恢复缓冲；否则零字节判 `.stalledNoData`、已有部分数据判 `.stalledAfterData(forwardedBytes:)` → 两者**都切镜像**，仅诊断文案区分。
- **③ 诊断文案分形态**：`.progressing` → 「watchdog · 数据缓慢到达（20s 增量 N 字节，累计 M 字节），延长观察第 K 轮」；`.stalledNoData` → 「零字节到达」；`.stalledAfterData` → 「数据中途停滞（先到达 N 字节后停止）」。报错文案附观察窗时长、换镜像次数与 `B站取证：截图反馈此段`。

**实测证据**：

- `streamStallVerdict(previousBytes:currentBytes:)` 单元断言覆盖三形态与 **16383 / 16384 边界**（`Build48FeatureTests.testStreamStallVerdictDistinguishesTwoStallShapes`）。
- 镜像链链路与 `mirrorRetryLimit = 3` 由 `Build48FeatureTests.testBiliMirrorRetryChainGuard` 守护，同时**断言 b47 三处不得回退**（`rewrittenBiliContentType` / `sniffedBiliMp4Mime` / `applyBiliCdnHeaders`）。
- 真机复测：用户确认「B站播放复测正常了」，b47 改写在多数书上已闭环；本 build 的镜像重试与 watchdog 二分需随包真机回归验证（**沙箱无 Swift 工具链，未能本地 xcodebuild**）。

### 11.5 改动文件清单

| 文件 | 需求 | 说明 |
| --- | --- | --- |
| `tingshu/UI/Discover/DiscoverScreen.swift` | 1 / 2 | 焦点隔离叶子视图（`DiscoverSearchField` / `DiscoverHistoryGate`）；删除折叠分类按钮，改常驻横向标签栏 + 音源切换联动 |
| `tingshu/UI/Shelf/ShelfScreen.swift` | 3 | 删除「导入」tab 与「暂无导入书籍」空状态页 |
| `tingshu/Playback/PlaybackManager.swift` | 4 | 镜像候选链、`mirrorCandidates` / `mirrorLock`、`takeNextMirrorCandidate`、`forwardedBytesTotal` 计数、`streamStallVerdict` 二分判定、`handleStreamWatchdogFired` 分形态处理与切镜像 |
| `tingshu/Services/PlaybackRepository.swift` | 4 | 新增 `getPlayUrlCandidates(src:albumId:chapterIdx:detailPath:)` |
| `tingshu/Services/BiliAdapter.swift` | 4 | 新增 `audioStreamUrlCandidates` / `extractPlayableUrlCandidates` / `selectStreamUrlCandidates` / `deduplicatedUrls`（原 `selectStreamUrl` 单值改为候选链） |
| `project.yml` | 版本 | `CURRENT_PROJECT_VERSION: 48`、`CFBundleVersion: "48"` |
| `tingshu/Info.plist` | 版本 | `CFBundleVersion` = 48 |
| `tingshuTests/Build29RegressionTests.swift` | 1 | 禁④守卫改写为「焦点态必须隔离在叶子视图」；版本断言 → 48 |
| `tingshuTests/Build32RegressionTests.swift` | 1 / 3 | 历史区显隐改为焦点驱动口径；书架导入 tab 翻转为否定断言 + 收藏/历史两 tab 肯定断言；新增 `codeOnly`（剔除整行注释）避免删除说明注释误伤 |
| `tingshuTests/Build44FeedbackTests.swift` | 1 | 历史区三截断形态否定断言 + `historyList` 直挂肯定断言 |
| `tingshuTests/Build45FeedbackTests.swift` | 1 | `history.count <= 8` 否定 + `frame(height: 160)` 否定 |
| `tingshuTests/Build48FeatureTests.swift` | 1–4 | **新增**：分类标签栏常驻、镜像重试链守卫、两种停滞形态判定、书架导入 tab 移除但外部导入保留 |
| `tingshuUITests/DiscoverNavigationUITests.swift` | 1 / 2 | 用例 C 锚点改常驻标签栏「推荐」；新增用例 H（聚焦后点书仍能推入 AlbumScreen） |

### 11.6 已知边界与未验证范围

- **沙箱无 Swift 工具链**：本 build 的编译验证依赖 GitHub Actions CI 的 `xcodebuild`；本地只做了括号配平、断言 needle 回查与逻辑仿真，**未本地跑通编译与 XCTest**。
- 镜像重试与 watchdog 二分的真机效果需随包在真机回归（重点：《择日飞升》长音频、X 1-5）。
- `readme` 中的 build 48 章节随源码包附载，便于离线核对改动与证据。



## 12. build 49 变更说明（v1.4.4 · CFBundleVersion 49）

b48 真机复测反馈两项遗留问题，本 build 修复。

### 12.1 问题 1 · B站部分视频 TLS 错误未走镜像重试

**真机证据**：《超清〈水-浒-传〉全86集 完整版reaction》这类 UP 主合集长视频播放失败，红字：
`player · NSURLErrorDomain -1200: A TLS error caused the secure connection to fail | play · 网络错误 NSURLErrorDomain -1200 ... (upos-sz-mirrorcos.bilivideo.com) | resolve · 直链域名 upos-sz-mirrorcos.bilivideo.com`。

**根因**：b48 的镜像重试链（`takeNextMirrorCandidate`，`mirrorRetryLimit = 3`）只在 **watchdog 检测到「取流停滞」** 时触发；而 TLS 握手失败（-1200）是 URL session delegate 层的**立即失败**——经 `failureRecorder` 记录 → `request.finishLoading(with: error)` → `AVPlayerItem` 转 `.failed` → `statusObserver` 分支直接拼终局错误，**全程没有进入镜像重试链**。这正是「大部分节点正常、个别镜像节点 TLS 失败就直接报错」的原因。

**修复方案**：

- **网络错误分类纯函数**：新增 `static func isMirrorRetryableNetworkError(_ error: Error) -> Bool`——只认 `NSURLErrorDomain` 的可重试码集：TLS/证书族 `-1200 ... -1213`、SecureTransport 遗留族 `-9800 ... -9808`、连接层 `-1001`（超时）/ `-1003`（cannotFindHost）/ `-1004`（cannotConnectToHost）/ `-1005`（连接重置）/ `-1006`（DNS 解析失败）/ `-1008`（资源不可用）。**结构性排除**：`-999` 取消（切章正常取消不重试）、`-1009` 断网（换镜像无用）、`-1000/-1002` URL 畸形、`-1011` 服务器响应错误（HTTP 层语义），以及一切非 `NSURLErrorDomain`（AVFoundation 黑盒「Cannot Open」、HTTP 状态透传）——**4xx/5xx（含 412 风控）不盲换镜像**由 domain 前置 guard 天然保证。
- **.failed 分支接入重试**：`statusObserver` `.failed` 分支在报终局错之前先过分类——`item === player.currentItem` 守卫（切章拆旧条目的迟到 `.failed` 不触发）→ `takeNextMirrorCandidate()` 有候选即**复用与 watchdog 完全相同的切换机制**：`recordLoaderMeta("网络错误 … → 自动切换镜像第 N 次 → host")` + `storeResolved(key: uri, url: next)` 重定向缓存 + `loadCurrentChapter(autoPlay: true, keepMirrorChain: true)` 重建条目（同一 `loadingRequest` 只能 `finishLoading` 一次）。**与 watchdog 共用同一 `mirrorAttempts` 计数，总预算仍是 `mirrorRetryLimit = 3`**。
- **链耗尽诊断**：镜像链耗尽才向用户报错，`[诊断]` 段追加「网络错误 → 已换镜像 N 次仍失败」；从未换过（无 backup 镜像）则如实标注「网络错误 → 无可用 backup 镜像」。

### 12.2 问题 2 · 历史搜索词条仍有重叠

**真机证据**（b49 复测截图）：搜索框激活、「最近搜索」区两条词条（水泫、凡人修仙传）——**两颗 chip 被叠进同一胶囊、只露出一个删除按钮**，词条文字互相叠压。

**根因（截图取证 + 代码推理双重确认）**：重叠形态**不是**行间重叠、也**不是** chip 内文字与删除按钮叠压，而是**相邻列 chip 横向叠压**。`LazyVGrid(columns: [GridItem(.adaptive(minimum: 44), spacing: 8)])` 的 adaptive 列宽按「可用宽度 ÷ (44 + 8)」**等宽切列**（实测 ~53pt/列），而 chip 带 `.fixedSize()`（b44 竖排回归防线）报告**完整固有宽度**（「凡人修仙传」~130pt）——子视图超出单元格宽度时以单元格锚点**溢出渲染**，把相邻列的 chip 盖住。

**修复方案**：新建 `tingshu/UI/FlowLayout.swift`（SwiftUI `Layout` 协议，iOS 16+，本项目 deploymentTarget 17.0）——单遍累进排布：`.unspecified` 提案取每颗 chip 固有尺寸，当前行放不下（`x > 0 && x + width > maxWidth`）才折行，行高取该行最高。排布由累进坐标唯一决定，**数学上不存在两条 chip 重叠的路径**；水平 8 / 垂直 6 对齐原 LazyVGrid 的列距行距（搜索页原 spacing 8/8 同款保留）。`DiscoverScreen.historyList` 与 `SearchScreen.historySection`（同款实现、同款缺陷）一并替换；**chip 自身形态（`lineLimit(1)` + 整体 `.fixedSize()`）完全不动**——b44 竖排回归防线（`Build45FeedbackTests`）继续生效。已知边界：单颗 chip 超过可用宽度（超长词）独占一行向右溢出裁剪，与 b45 起既有行为一致，非本次回归。

### 12.3 改动文件清单

| 文件 | 问题 | 说明 |
| --- | --- | --- |
| `tingshu/Playback/PlaybackManager.swift` | 1 | 新增 `isMirrorRetryableNetworkError` 分类纯函数；`statusObserver` `.failed` 分支接入镜像重试 + `networkMirrorNote` 终局诊断 |
| `tingshu/UI/FlowLayout.swift` | 2 | **新建**：`Layout` 协议流式布局（累进放置、折行判定、行高累进） |
| `tingshu/UI/Discover/DiscoverScreen.swift` | 2 | `historyList` 的 `LazyVGrid` → `FlowLayout(horizontalSpacing: 8, verticalSpacing: 6)`，chip 形态不变 |
| `tingshu/UI/Search/SearchScreen.swift` | 2 | `historySection` 同款替换为 `FlowLayout(horizontalSpacing: 8, verticalSpacing: 8)`（同款缺陷一并修复） |
| `project.yml` | 版本 | `CURRENT_PROJECT_VERSION: 49`、`CFBundleVersion: "49"` |
| `tingshu/Info.plist` | 版本 | `CFBundleVersion` = 49 |
| `tingshuTests/Build49FeatureTests.swift` | 1 / 2 | **新增**：网络错误分类直调（真/伪码集全覆盖）、TLS 重试接线面、分类函数无 HTTP 分支、FlowLayout 存在 + 两屏接线 + chip 横排保留、版本 49 |
| `tingshuTests/Build32RegressionTests.swift` | 2 | 历史 chip 布局断言改写为 FlowLayout 形态 + adaptive 等宽列否定断言 |
| `tingshuTests/Build29RegressionTests.swift` | 版本 | `CURRENT_PROJECT_VERSION` 断言 → 49 |
| `tingshuTests/Build45FeedbackTests.swift` | 守卫同步 | `testLegacyYtysxsPlaybackErrorMessageGuard` 按组长口径改写：「悦听（已下线）」标注随 b48 导入列表删除而消失，改为断言 `struct ImportedBookRow` / `struct ImportedBookGridItem` 声明不存在（`struct ` 前缀防误中注释） |

### 12.4 守卫证据

- **问题 1**：`Build49FeatureTests.testMirrorRetryableNetworkErrorClassification` 直调分类函数（可重试 -1200/-1213/-9803/-1001/-1003/-1005/-1006 与不可重试 -999/-1009/-1000/-1002/-1011、AVFoundationErrorDomain/POSIX 共 16 例）；`testTLSFailureWiredIntoMirrorRetryChain` 断言接线面（分类调用、当前条目守卫、切镜像诊断文案、storeResolved/keepMirrorChain 同机制、耗尽文案）+ 分类函数体局部无 `412`/`statusCode`/`http`（4xx 不盲换的结构性保证）。
- **问题 2**：`Build49FeatureTests.testHistoryChipsFlowLayoutNoOverlap` 断言 FlowLayout 协议实现、折行累进判定、两屏接线、adaptive 等宽列零残留、chip 横排形态保留；`Build32RegressionTests` 历史区断言同步改写。
- **逻辑仿真（沙箱）**：分类码集 22 例全过；flowPositions 折行坐标仿真（53+130pt 同行不重叠、8×100pt@343pt 三行、行距 ≥ 行高+6、超宽首颗独占一行）全过；括号配平 + 守卫 needle 回查 64 项全过。

### 12.5 已知边界与未验证范围

- **沙箱无 Swift 工具链**：编译与 XCTest 依赖 CI `xcodebuild` 兜底；本地只做括号配平、needle 回查与逻辑仿真。
- TLS 重试的真机效果需随包回归（重点：镜像节点 TLS 失败的 B 站长视频能否自动换源播放、诊断是否标注换镜像次数）。
- 历史词条布局的真机效果需随包回归（重点：多词条换行无叠压、b44 竖排不复发）。
- `Build45FeedbackTests.testLegacyYtysxsPlaybackErrorMessageGuard` 的改写与组长远端 b48 守卫修正同口径，推送时以先到者为准、内容一致不冲突。

## 13. v2.2.4 · build 93：喜马拉雅 / 唔语蜻蜓FM

- 新增 `XimalayaAdapter`：搜索 `revision/search`、详情 `revision/album`、章节非 v1 `revision/album/getTracksList`（按 30 条/页翻全）、播放 `mobile-playpage/track/v3/baseInfo/{albumId}`（带 `reqId` 毫秒时间戳）+ AES-128-ECB / PKCS7 解密 `playUrlList[].url`。
- 新增 `wuyu_qingting` 入口，复用已验证 `search.qtfm.cn` / `webapi.qtfm.cn` 链路；旧 `qingting` 常量、适配器与路由仅保留存量书架兼容，从搜索、发现页、音源管理全部用户可选清单隐藏。
- `PinnedDomainAllowlist` 后缀域新增 `ximalaya.com` / `xmcdn.com`；fail-closed 语义不变。
- 版本落点：MARKETING_VERSION 2.2.4 / CURRENT_PROJECT_VERSION 93；守卫 Build93FeatureTests 固化双端清单、路由、播放、AES 解密与版本断言。

## 14. v2.2.5 · build 94：启动不弹窗 / 音源链路修复

- `ContentView` 冷启动与回前台不再赋 `launchUpdateInfo`、不再渲染启动更新覆盖层；只触发 `autoCheckOnLaunch` / `autoCheckOnForeground` 写「有更新」标记与「我的」Tab 红点，用户主动进「我的」→「检查更新」才展开面板。Android `app.dart` 同步移除 `launchUpdateResult` 广播与 `showDialog`，保留 `availableVersion` 红点监听。
- 修复蜻蜓 FM 章节 `NSURLErrorDomain -1002`：`QingtingAdapter.categoryBooks` 的 `for source in jsonSources` 循环变量遮蔽函数参数，把接口 URL 写成专辑 source，进入详情后 `chapters(src: URL)` 落入 `unsupportedURL`。循环变量改名 `endpoint`，`sourceId` 传函数参数 `wuyu_qingting`。
- 喜马拉雅章节：`XimalayaAdapter.chapters` 由纯串行分页改为「首页取 total → 分批并发（`chaptersConcurrency=6`）拉剩余页并保序」，单页失败留空不拖垮整体；Android `XimalayaApi.chapters` 同步用 `Future.wait` 并发。`AlbumScreen` 章节加载改非结构化 `Task` 脱离视图取消传播，`URLError.cancelled` 显示中文「章节加载中断，请重新进入重试」。
- `PlaybackManager` 两处「B站取证：截图反馈此段」诊断插入加音源判断（仅 `SourceRegistry.BILI`），消除喜马拉雅/蜻蜓播放失败串出 B站诊断。
- 音源管理「蜻蜓FM」备注由「唔语链路」改为 nil（双端）；`wuyu_qingting` 标识保留在内部。
- 版本落点：MARKETING_VERSION 2.2.5 / CURRENT_PROJECT_VERSION 94 / Android 2.2.5+43；Build94FeatureTests 双端守卫，Build83/87/92 旧弹窗断言同步为新行为。

## 15. v2.2.6 · build 95：配置驱动的付费网关链路

- 新增 `WuyuGateway.swift`（iOS）/ `wuyu_gateway.dart`（Android）：付费网关客户端。网关地址、解析路径、请求方法、鉴权头、响应字段路径全部由云函数 `/latest` 的 `gateway` 配置下发（`GatewayConfigStore` / `GatewayConfigStore`），App 不写死任何端点——第三方网关 HTTP→HTTPS、`/bp/url2` 改版等变化只改云端配置即可生效，无需重发版。
- Bearer JWT 鉴权：token 为服务端 HS256 签发、App 端不能本地生成；通过 `tingshu://settoken?jwt=...` 深链写入（iOS `HomeShortcuts.gatewayToken` + `ContentView.onOpenURL`；Android Manifest scheme + `MainActivity.consumeGatewayToken` + `tingyou/deeplink` Channel），并在「我的 → 网关鉴权 Token」提供手动粘贴入口。双端 token 各自存 UserDefaults / SharedPreferences。
- 付费章节分流：`PlaybackRepository`（iOS）/ `SourceRouter`（Android）对 `isPaid` 章节先尝试网关解析；网关未配置 / 未授权 / 解析失败一律回落原 `PaidError` / `QingtingPaidException` 提示（「到 App 内收听」），免费章节与既往行为完全一致。
- `PinnedDomainAllowlist.isAllowed` 在 fail-closed 前提下合并网关配置下发的 `allowHosts`（后缀匹配），无配置时为空、行为不变。Android 走 HTTPS 默认网络策略，无需改 network_security_config。
- 云函数 `index.js`：`/latest` 新增 `gateway: GATEWAY_CONFIG`，默认 `enabled: false`，待抓包拿到新协议与有效 token 后仅需更新云函数配置。
- 版本落点：MARKETING_VERSION 2.2.6 / CURRENT_PROJECT_VERSION 95 / Android 2.2.6+44；新增 Build95FeatureTests 双端守卫，21 个历史守卫的版本断言同步为新值。


## 16. v2.2.9 · build 98：独立授权码入口

- 「我的」页新增「授权 → 授权码」独立入口（iOS `GatewayTokenScreen` / Android `GatewayTokenScreen`），不再只能在「建议反馈」里粘贴长 JWT。
- 输入时即时显示识别到的字符数、三段长度、uid 尾号与结构校验结果；保存前仍走 JWT 结构校验 + 网关第一跳验签，无效不保存。
- 支持查看当前已保存状态（尾号）与一键清除；原「建议反馈」粘贴、`tingshu://settoken?jwt=` 深链继续兼容。
- 鉴权失败文案统一指向「我的 → 授权码」。
- 版本落点：MARKETING_VERSION 2.2.9 / CURRENT_PROJECT_VERSION 98 / Android 2.2.9+47；新增 Build98FeatureTests 双端守卫。


## 17. v2.3.0 · build 99：更新红点修复 + 授权码回归反馈框

- 「我的」Tab 更新红点由 tabItem 内 overlay 自绘圆点（iOS 17 会被 UITabBar 裁剪而不可见）改为系统原生 `.badge(hasUpdateBadge ? 1 : nil)`，挂在 tab 内容视图上，随 `@AppStorage updateAvailableVersion` 自动刷新。Android 端继续用 Material 3 `Badge` 角标。
- 撤销 v2.2.9 新增的独立「授权码」入口：iOS `GatewayTokenScreen` / Android `GatewayTokenScreen` 均移除；授权码回归「我的 → 建议反馈」文本框粘贴，`tingshu://settoken?jwt=` 深链继续兼容。
- `GatewayTokenStore.isExact(_:)` / `GatewayTokenStore.isExact(String:)`：严格长度校验（332 字符 + 三段 36/251/43），在网关验签前拦截 331 错版；`diagnostic` 实时回显字符数与三段长度，反馈框粘贴时即标红提示。
- 鉴权失败文案统一改回「我的 → 建议反馈」。
- 版本落点：MARKETING_VERSION 2.3.0 / CURRENT_PROJECT_VERSION 99 / Android 2.3.0+48；改写 Build83（红点写法）与 Build98（入口回归/严格校验/版本）守卫。


## 18. v2.3.1 · build 100：修复 Android 音源管理页解锁后不显示喜马/蜻蜓

- 根因：Android `source_manage_screen.dart` 音源管理页写死 `_rows.where((r) => !gatedSources.contains(r.id))` 过滤，完全没读启动授权快照 `authUnlocked`。因此即便授权码已保存、发现页/搜索已解锁并出现喜马/蜻蜓，音源管理页仍永久剔除这两个源。iOS 端正确走 `SourceRegistry.visible(model.rows.map(\.id))`，故 iOS 无此问题。
- 修复：Android 音源管理页改为 `SourceRegistry.visible([r.id]).contains(r.id)`，与 iOS 同构——解锁后按快照显示、未解锁时剔除。探测逻辑仍覆盖全量搜索源，不受影响。
- 守卫：改写 Build95（原守卫反而锁定了写死过滤这一缺陷写法）、新增 Build100FeatureTests（校验两端音源管理页均走 visible、不得写死剔除、版本落点）。
- 版本落点：MARKETING_VERSION 2.3.1 / CURRENT_PROJECT_VERSION 100 / Android 2.3.1+49；双端 README 同步。
