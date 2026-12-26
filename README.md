# 听书（Tingshu）

![平台](https://img.shields.io/badge/platform-iOS%20%7C%20Android-blue)
![最新版本](https://img.shields.io/github/v/release/tangxl00/tingshu)
![协议](https://img.shields.io/badge/license-MIT-blue)

**自用听书软件**：iOS / Android 双端，免登录、无广告，聚合多个公开音源，专注长时间收听。

> 非官方个人项目，与任何内容平台无官方关联或背书。应用本身不存储、不修改、不二次分发任何音源内容。
>
> 软件开通优化建议通道，在我的-建议反馈中进行反馈


---

## v2.7.3 预览

发现、热榜和我的三个页面移除了顶部标题，底部标签保留。音源名称统一显示为「听友」和「蜻蜓」。发现页浏览分类时仍使用宫格。提交搜索后，搜索框下方直接按相关度显示单列书籍列表，点整行打开详情或选择版本。筛选栏和 30 秒试听入口已移除。

从详情返回时保留本次搜索的关键词和滚动位置，用浅蓝色标出刚打开的书。部分音源失败时，结果照常展示，可在列表末尾单独重试失败音源。全部失败时可在页面中间重新搜索。

启动追更优先检查正在听的书，尚未恢复播放器时按最近一次收听记录判断。缓存仍共用 10 个文件、300 MB 的上限，优先保留当前章、后续播放章节和这本书的其他新章。

## 听书 v2.7.2

[下载 Android 与 iOS 安装包](https://github.com/tangxl00/tingshu/releases/tag/v2.7.2) · [双端功能与安装说明](docs/v2.7.2.md)

> 安卓 v2.6.3 与 v2.7.1 及 v2.7.2 的签名不同，无法覆盖安装。卸载旧版可能清除收藏、收听进度和下载。需要保留这些数据时，请勿卸载旧版。

底部导航依次为书架、发现、热榜、我的，默认打开书架。发现页各音源的分类、热榜四个分榜、收听历史都用书籍宫格，手机常规字号每行三本。

书架右上角「管理」可以切换列表或宫格、按时间或名字排序。长按书籍可选择一本或多本，点击空白处退出选择。确认删除后仅移除所选收藏，收听历史保留，支持撤销。

每次冷启动都会检查收藏更新，Wi-Fi 和蜂窝网络下均会自动缓存每本书最多 5 个新章。使用蜂窝网络时会消耗移动流量。

「我的 → 常用」第一项是「听书历史」，下方是「启动页面」。播放器设置已移到完整播放器底栏。章节、换源候选、倍速和音源管理保留列表。书架外部导入和备份与同步入口已移除。移除入口不会主动清除数据。

## 功能特性

### 发现与搜索

- 分类浏览：按所选音源展示原始分类；听友推荐 / 最新 / 热门 / 连载 / 评书，B 站 6 类，悦听 10 类，
- 音源切换：发现页顶部「音源：」下拉可选全部已启用音源；新音源接入后自动登记、双端一致（由 `SourceRegistry.discoverSources` 统一驱动）。
- 从底部「热榜」打开榜单，浏览热播、上升、完本和追更榜单。
- 聚合搜索并行检索启用的音源，合并书名与已知作者一致的版本，支持单独重试失败音源。
- 搜索自动限定在「有声小说」范围，过滤解说、漫推、短视频等无关内容；Android 端分「听书 / UP 主」两个标签。
- 搜索历史：聚焦搜索框时展示，点填即搜，支持单条删除与一键清空。
- 上拉分页加载，失败可一键重试；分类结果本地缓存，减少重复请求。
- 音源管理：「我的 → 常用 → 音源管理」可独立启停各音源，至少保留一个启用源。

### 播放器

- 分 P 即章节：自动连播、上一章 / 下一章、章节面板（当前章居中、已听 ✓、时长展示）。
- 每本书单独记忆倍速，0.5× 至 4× 共 11 档。支持续听回退和长按加速。底部工具依次为章节、换源、定时、倍速、设置。在完整播放器点爱心即可收藏。迷你播放器保留播放与暂停。
- 书籍详情与播放器的章节列表取消搜索框。超过 100 章时显示可横向滑动的分段按钮，每 50 章一组，末组按实际章数显示。
- 断点续播：退到后台、切章、退出应用均保存进度，历史精确到「第 N 章 MM:SS」。
- 睡眠定时可选 5、10、15、30、45、60、90 分钟，指定时间或听完 1 至 3 章。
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

- 分开显示本章进度和全书已听完章节数。
- 「我的 → 常用 → 历史」支持按记录续听、删除单条和确认清空。
- 外观模式：跟随系统 / 浅色 / 深色。
- 联网重新启动应用时自动检查新版本。从后台回到前台时，距离上次自动检查成功满 30 分钟才会再查。
- 发现新版本后，「我的」出现角标，「检查更新」旁显示「有更新」。随时可点「我的 → 检查更新」阅读说明和选择下载源。应用不会强制弹窗或自动安装。
- 独立免责声明页，双端文案一致。
- 授权码：在「我的 → 建议反馈」文本框直接粘贴 JWT（或 `tingshu://settoken` 深链），保存前严格校验 332 字符/三段 36-251-43，并做网关验签；输入时实时显示字符数与三段长度，一次保存长期生效。



---

## 下载与安装

前往 [Releases](https://github.com/tangxl00/tingshu/releases/latest) 下载最新版本。

### Android

- 下载 `tingyou-android-release.apk`，适用于 ARM64 设备。
- 正式包名为 `dev.pages.tingyou`。本版已用正式证书签名，和 v2.6.3 的签名不同，无法覆盖安装该版本。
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

- **iOS** 在 GitHub 托管的 Apple Silicon 运行器上分别测试和归档。模拟器测试独立运行，打包后核对版本号、后台音频、网络配置、图标和启动屏。
- **Android** 在 GitHub 上运行 Flutter 测试、静态分析和打包。正式构建校验 ARM64 包名、版本、架构和签名，并与上一版 APK 的证书比对。
- **发布**：推送 `v*` tag 触发双端工作流，自动创建 GitHub Release 并附上 APK 与未签名 IPA；App 内「检查更新」读取该 Release。
- **版本约定**：双端 marketing version 相同，末段十进制逐次累加；每次升版本/功能更新必须同步 README，版本号与功能描述以本次发布为准。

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
