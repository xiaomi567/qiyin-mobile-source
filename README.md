# 栖音音乐手机版（MiuMusic）源码

> **独立仓库**，与气泡水Pro、栖音桌面端分开。version 1.52.0，包名 `com.miumusic.miu_music`。

## 重点功能源码入口（本次关注）

| 功能 | 核心文件 |
|---|---|
| **6 套播放页皮肤**（经典 / Apple Music / 流光 / 浮光 / 星澜 / 澄光） | `lib/ui/pages/player_page.dart`、`lib/services/player_service.dart`、`lib/core/cover_palette.dart`、`lib/ui/widgets/aurora_flow.dart` |
| **音源配置管理**（整块） | `lib/ui/pages/plugins_page.dart`、`lib/plugins/plugin_manager.dart`、`lib/plugins/`、`lib/ui/widgets/plugin_batch_import.dart` |
| **云播推荐**（整块，QQ/网易/酷狗/汽水日推） | `lib/ui/widgets/qishui_roam_section.dart`、`lib/ui/pages/cloud_daily_page.dart`、`lib/services/qishui_recommend.dart` |
| **音乐榜单**（整块） | `lib/ui/pages/ranks_page.dart`、`lib/ui/pages/listen_rank_page.dart`、`lib/ui/widgets/xiaoai_rank_section.dart` |
| **首页 · 我的歌单**（整块） | `lib/ui/pages/home_page.dart`、`lib/ui/widgets/cloud_playlist_section.dart`、`lib/ui/pages/cloud_playlist_page.dart` |
| **本地音乐**（整块） | `lib/ui/pages/local_music_page.dart`、`lib/services/local_music_service.dart`、`lib/ui/pages/scan_settings_page.dart` |

> 签名 keystore 未随源码提供，请自行配置 `android/app/build.gradle.kts`。`lib/core/secret.dart` 内为运行时混淆串（非明文），核心鉴权在服务端。

---

一个 **Flutter + Miuix（HyperOS 风格）** 的在线音乐客户端，支持 **LX 自定义音源** 与 **MusicFree 插件** 双插件体系，内置酷狗 / QQ / 网易云 / 汽水音乐搜索与播放。

**已提供可直接安装的 APK**：`MiuMusic-v1.0.6-arm64.apk`（22 MB，`com.miumusic.miu_music`，minSdk 24 / targetSdk 36，debug 签名）；老机型可用 `MiuMusic-v1.0-v7a.apk`（18 MB）。

---

## 1. 功能

| 模块 | 说明 |
| --- | --- |
| 界面 | HyperOS / Miuix 组件库（`flutter_miuix`），4 个主 Tab + 全屏播放页 + 迷你播放条 |
| LX 音源 | 拉取远端 LX 脚本 → QuickJS 沙箱执行 → 读取 `inited` 音源声明 → 调用 `request` 处理器取流 |
| MusicFree 插件 | CommonJS 方式加载插件，调用 `search / getMediaSource / getLyric` |
| 平台 | 酷狗（LX + MusicFree）、QQ、网易云（LX 内置搜索）、汽水音乐（MusicFree） |
| 播放 | `just_audio`，队列 / 上一首 / 下一首 / 随机 / 单曲循环 / 拖动进度 |
| 播放页 | 大封面 + 模糊封面背景 + **封面自动取色**、点击音质标签切换音质、音量滑杆、收藏 / 队列 |
| 播放列表 | 当前歌曲 + 顺序/随机、单曲循环开关 + 接下来播放列表 + 底部迷你控制，整页同样自动取色 |
| 歌词页 | 点播放页「歌词」按钮或封面进入；逐行高亮、自动滚动、上下渐隐、封面 Hero 过渡 |
| 音源配置 | 音源总开关、启用/停用、按音源「检测」可用性与耗时、重载 |
| 歌单导入 | 音乐库「导入歌单」支持汽水歌单链接/ID，导入后进入歌单详情页 |
| 发现页 | **今日推荐 + 推荐榜单 + 推荐歌单**（网易云），海报横滑卡片、点开即播；歌单一次展示 15 个 |
| 播放页 | 四种皮肤（经典 / Apple Music / 流光 / **浮光**）；⋮ 菜单含睡眠定时、播放历史 |
| 存储与缓存 | 占用统计、歌曲缓存上限与有效期、图片/歌曲/歌词分项清理、一键清空 |
| 音源配置 | 启用/停用、逐音源检测、**导入音源配置**（网络 URL / 本地脚本，自动识别 LX 与 MusicFree） |
| 音质 | 128k / 320k / flac / Hi-Res / 母带等，按音源声明自动降级 |
| 其他 | 收藏、最近播放、主题切换、汽水 sessionid、插件热重载与运行日志 |

---

## 2. 架构

```
UI (miuix)
  └─ PlayerService ── PluginManager ──┬─ LxPlugin ────── JsSandbox(QuickJS) ── assets/js/lx_runtime.js
                                      │                    └─ HTTP 桥 → Dio
                                      └─ MusicFreePlugin ── JsSandbox(QuickJS) ── assets/js/prelude.js
                                                           └─ axios 兼容层 → HTTP 桥 → Dio
```

### 2.1 JS 沙箱为什么这样写

`flutter_js` 的 Android 实现（QuickJS）中 `evaluate` 是**同步**的，没有事件循环。因此：

1. JS 发起网络请求时，调用 `sendMessage('http', json)` 把请求交给 Dart；
2. Dart 用 Dio 真正发请求，完成后 `evaluate` 回 `__httpDone(id, ok, data)` 兑现 Promise；
3. Dart 侧在 `JsSandbox.evalAsync()` 里循环执行 `executePendingJob()` 并轮询 `__promiseState(id)`，直到 Promise 完成或超时。

这样插件里的 `async/await`、`axios` 都能正常工作，而且不需要改插件源码。

### 2.2 LX 适配

LX 脚本的接口约定：

```js
const { EVENT_NAMES, request, on, send, utils, env, version } = globalThis.lx
on(EVENT_NAMES.request, ({ source, action, info }) => { ... })
send(EVENT_NAMES.inited, { status: true, sources: { ... } })
```

本项目在 `assets/js/lx_runtime.js` 中实现了 `lx.request / lx.on / lx.send / lx.utils`，
并在 `LxPlugin` 中：

- 从脚本头部注释解析 `@name / @version / @author`；
- 读取 `inited.sources` 得到音源与音质声明（含中文档位标签）；
- 取流时构造 `{ source, action: 'musicUrl', info: { type, musicInfo } }`；
- `musicInfo` 会把 `hash` 填成平台 ID（酷狗 hash / QQ songmid / 网易 id）。

> 该 LX 脚本只提供 `musicUrl`，不提供搜索，因此搜索由客户端内置接口完成（`lib/plugins/lx_search.dart`）。

### 2.3 MusicFree 适配

`assets/js/prelude.js` 提供了 CommonJS 环境与最小依赖：

| 依赖 | 实现程度 |
| --- | --- |
| `axios` | 完整请求链路（get/post/request/create、params、headers、responseType） |
| `Buffer` | utf8 / base64 / hex、concat、slice |
| `crypto-js` | 仅 `MD5` |
| `he` | `decode`（常用实体 + 数字实体） |
| `cheerio` | 仅 `load(html).text()` |
| `qs` / `url` | 基础 stringify / parse |

汽水插件只依赖 `axios`，可完整运行；酷狗插件额外用到 `cheerio / crypto-js / he`，已提供最小实现。

---

## 3. 已验证的接口链路

构建前已用真实请求验证（2026-10）：

```
酷狗搜索  GET mobilecdn.kugou.com/api/v3/search/song?keyword=周杰伦
          → hash = b3a52a7a958bf0aed0ebfba2e9a818b7

LX 取流   GET api.guazi.fun/lx/url?key=…&source=kg&songId=<hash>&quality=320k
          → 200 {"code":200,"url":"http://fsandroid.tx.kugou.com/….mp3"}

四个平台同一接口均返回真实可播放地址：
  tx 0039MnYb0qxYhV      → isure.stream.qqmusic.qq.com/M800….mp3
  wy 2652820720          → m801.music.126.net/….mp3
  kw 440615              → kw-er.kuwo.cn/….mp3
  sd 7676337516358617115 → api.guazi.fun/lx/soda/stream?token=…
```

LX 脚本 `inited` 声明支持：`kw / kg / tx / wy / sd / mg`，音质含 `128k / 320k / flac / hires / master / atmos` 等。

JS 层同样做过端到端验证（Node 环境模拟宿主）：

- 汽水插件 `search` → 20 条结果；`getMediaSource` → douyinvod 音频直链；`getLyric` → LRC；
- 酷狗 MusicFree 插件 `search` → hash；`getMediaSource` → 320k MP3；
- LX 脚本 `inited` → 6 个音源；`musicUrl` → MP3。

---

## 3.5 已构建产物

| 项 | 值 |
| --- | --- |
| 文件 | `MiuMusic-v1.0-arm64.apk`（arm64）<br>`MiuMusic-v1.0-v7a.apk`（armeabi-v7a） |
| 大小 | 58.4 MB（含 arm64 / armeabi-v7a / x86_64） |
| 包名 | `com.miumusic.miu_music` |
| 版本 | 1.0.9（versionCode 2018） |
| minSdk / targetSdk | 24 / 36 |
| 签名 | Android Debug（可直接安装，上架需自行配置 keystore） |
| MD5 | arm64 `edb195811ba45d7b6adbcf2226c9d2bd`<br>v7a `56048c633431254e2149c1134bae36c3` |

安装：`adb install -r MiuMusic-v1.0.9-arm64.apk`，或手机允许「未知来源」后直接点开。

构建环境备注（已在工程内配置好）：

- `android/gradle/wrapper/gradle-wrapper.properties` 使用腾讯云 Gradle 镜像（官方地址会跳 GitHub，国内易失败）；
- `android/gradle.properties` 把 Gradle 堆降到 3G、关闭并行，并加 `kotlin.jvm.target.validation.mode=warning` 以兼容 `flutter_js` 的旧 Kotlin target；
- `main()` 首帧前不做任何 `await`（避免 SharedPreferences 异常导致卡在启动图）；
- AndroidManifest 关闭 Impeller（`EnableImpeller=false`），规避部分机型 Vulkan 黑屏。

## 4. 运行

环境：**Flutter 3.41+（Dart 3.12.2+）**，Android SDK 21+。

```bash
cd miu_music

# 首次：补齐 android / ios 平台工程，并写入网络权限
bash tool/bootstrap.sh

# 或者手动：
# flutter create --org com.miumusic --project-name miu_music .
# flutter pub get

flutter run
```

`bootstrap.sh` 会自动：

- 调用 `flutter create` 生成平台目录；
- 还原 `lib/` 与 `pubspec.yaml`（避免被模板覆盖）；
- 给 `AndroidManifest.xml` 加 `INTERNET` 权限与 `usesCleartextTraffic="true"`（LX 返回的音频地址是 http）。

iOS 需要在 `Info.plist` 增加 `NSAppTransportSecurity → NSAllowsArbitraryLoads = true`（音频 CDN 多为 http）。

---

## 5. 目录

```
lib/
├── main.dart                    依赖注入入口
├── app.dart                     MaterialApp + MiuixTheme
├── core/
│   ├── app_config.dart          接口 / 插件地址、音源名称
│   └── js_sandbox.dart          QuickJS 沙箱 + Promise 轮询 + HTTP 桥
├── models/music_track.dart      MusicTrack / PluginSource
├── plugins/
│   ├── music_plugin.dart        插件抽象
│   ├── lx_plugin.dart           LX 适配器
│   ├── lx_search.dart           酷狗 / QQ / 网易云 搜索
│   ├── musicfree_plugin.dart    MusicFree 适配器
│   └── plugin_manager.dart      路由与生命周期
├── services/
│   ├── http_service.dart        Dio + 桥接
│   ├── player_service.dart      播放队列
│   ├── library_store.dart       收藏 / 最近播放
│   └── settings_store.dart      主题 / 音质 / sessionid
└── ui/
    ├── shell.dart               底部导航 + 迷你播放器
    ├── pages/                   home / search / player / library / plugins / settings
    └── widgets/                 song_tile / mini_player / track_cover
assets/js/
├── prelude.js                   CommonJS、Buffer、axios、md5、qs…
└── lx_runtime.js                LX 的 lx.on / lx.send / lx.request
```

---

## 5.5 界面预览

| 播放页 | 歌词页 |
| --- | --- |
| ![player](docs/player-preview.png) | ![lyrics](docs/lyrics-preview.png) |

| 播放列表 | 歌单详情（导入） |
| --- | --- |
| ![queue](docs/queue-preview.png) | ![sheet](docs/sheet-preview.png) |

> 截图由 Flutter 测试引擎渲染（无封面时显示占位图），背景色随封面主色变化。

歌词来源：

| 音源 | 歌词接口 |
| --- | --- |
| 酷狗 | `krcs.kugou.com/search` → `lyrics.kugou.com/download`（base64 LRC） |
| QQ | `c.y.qq.com/lyric/fcgi-bin/fcg_query_lyric_new.fcg` |
| 网易云 | `music.163.com/api/song/lyric` |
| 汽水 | MusicFree 插件 `getLyric` |

## 5.6 歌单导入

音乐库右上角「导入歌单」→ 粘贴汽水歌单链接或纯数字 ID → 调用 MusicFree 插件
`importMusicSheet(urlLike)`，插件内部拉取歌单全部曲目并返回 `musicList`，
客户端落库到本地（SharedPreferences），进入歌单详情页可直接播放。

## 5.7 导入音源配置

「设置 → 音源配置管理」底部提供两个入口：

| 入口 | 行为 |
| --- | --- |
| 网络导入 | 输入脚本 URL，自动下载并识别类型 |
| 本地导入 | 直接选择本机 `.js/.txt` 文件读取，也支持粘贴脚本全文 |

识别规则：含 `EVENT_NAMES` / `globalThis.lx` 判为 **LX 脚本**（替换当前 LX 音源）；
含 `module.exports` 且导出 `getMediaSource` / `supportedSearchType` 判为 **MusicFree 插件**
（作为独立音源追加，参与搜索与取流）。导入失败会给出可读原因，不会出现堆栈。

## 5.8 稳定性修复（1.0）

| 问题 | 原因与处理 |
| --- | --- |
| 点开歌单满屏 `PlatformException…SharedPreferencesApiRegistrar.getAll` | 旧的 `.flutter-plugins` 索引让 Gradle 解析到与 Dart 侧不匹配的 AAR。已清理索引并重新构建；同时 `SettingsStore` / `LibraryStore` 全部读写加降级保护，存储不可用时只丢数据、不抛异常 |
| 重启后主题变回浅色 | 设置页只保留「浅色 / 深色」两个选项，默认深色；选择会持久化，不再跟随系统（避免系统浅色把界面刷白） |
| 重启后导入的歌单消失 | 由上一条同源；另外歌单反序列化改为逐条 try/catch，单条损坏不会清空整个列表 |
| 页面异常露出整段堆栈 | Release 下 `ErrorWidget` 只显示「这个页面出了点问题，返回上一页重试即可」 |

## 5.9 播放页 ⋮ 菜单（1.0.3）

| 项 | 说明 |
| --- | --- |
| 播放页皮肤 | 经典 / Apple Music / 流光（浅色 + 歌词预览）/ 浮光（全屏封面 + 歌词浮层，极简控制） |
| 睡眠定时 | 15 / 30 / 60 / 90 分钟后自动暂停，菜单显示剩余时间，可随时关闭 |
| 播放历史 | 弹出最近 60 首，当前曲目带波形标记，点任意一首立即播放 |
| 启动记忆 | 上次播放的歌曲写入本地，重新打开 App 时恢复在迷你播放条（不自动播放） |

### 1.0.3 变更

- **今日推荐按天缓存**：以 `rank.daily.YYYY-MM-DD` 为键落盘，0 点后键变化自动重新拉取，当天重启复用缓存。
- **推荐榜单**：横滑列表直接展示全部榜单（不再截断 10 个），移除「更多榜单」文字。
- **推荐歌单**：移除「更多歌单」文字与海报上的播放量角标。
- **主题**：设置页提供「浅色 / 深色」两个选项（默认深色，选择持久化）。
- **升级不清数据**：包名与签名不变，`adb install -r` 覆盖安装会保留收藏、歌单、设置与播放记录。

### 1.0.5 变更

| 项 | 说明 |
| --- | --- |
| 存储与缓存 | 「设置 → 存储与缓存」：缓存占用统计、歌曲缓存上限（256M/512M/1G/2G）、有效期（3/7/15/30 天）、歌曲/图片/歌词分项清理、清除全部 |
| 浮光皮肤 | 全屏封面 + 取色渐变 + 歌词浮层，极简控制（只在 ⋮ → 播放页皮肤切换） |
| 歌单导入 | 支持选择来源：自动识别 / 汽水音乐 / 酷狗音乐；酷狗走 MusicFree `importMusicSheet` |
| 默认浅色 | 首次启动为浅色主题，设置里可切回深色并持久化 |
| 更新检测 | 「关于 → 检查更新」读取发布页/JSON，比较 versionCode 后提示；更新地址可在弹窗内填写 |
| 关于文案 | 改为多音源播放器介绍 |

### 1.0.9 变更

| 项 | 说明 |
| --- | --- |
| 移除内置 LX | 不再内置 `/lx/script` 接口，音源全部由用户导入；搜索源只剩已启用的插件 |
| 播放修复 | 汽水/酷狗/网易直链补上 `User-Agent`/`Referer`（缺头会被 CDN 拒绝，表现为无声）；播放 2 秒仍未推进会自动换 `setUrl` 重试一次 |
| 数据恢复 | 收藏/最近/歌单除 prefs 双写外，再落一份 `miu_library.json` 到应用私有目录；升级后 prefs 为空会从文件恢复并回写 |
| 音源管理 | 自定义插件卡片**长按可移除**；启用某个 LX 脚本时自动停用其他 LX，保证同时只有一个生效 |

### 1.0.6 变更

| 项 | 说明 |
| --- | --- |
| 浮光皮肤 | 移除底部进度条与控制条，只保留封面 + 歌名 + 歌词浮层；点击歌词暂停/播放，双击进歌词页，长按更多 |
| 缓存页 | 标题改为「缓存」，去掉底部说明文案 |
| 原生媒体通知 | `just_audio_background` + `AudioService`：通知栏/锁屏显示封面、歌名、歌手，支持暂停/上一首/下一首；初始化失败自动回退到无声通知模式，不影响播放 |
| 导入音源 | 导入的 LX / MusicFree 脚本作为独立音源追加，不再覆盖已配置的内置 LX；配置持久化到本地，重启自动恢复 |
| 侧滑返回 | 全局改用 Cupertino 转场，页面可从左缘右滑返回 |
| 音频输出 | 「设置 → 播放 → 不与其他应用一同播放」：开启后使用 `gainTransientMayDuck`，不抢占其他应用的音频焦点 |
| 强制更新 | **双通道**：① 远程发布页/JSON；② 内置 `AppConfig.latestVersionCode`（离线兜底）。任一通道发现更高版本就弹窗，`force` 时不可关闭（`PopScope` 拦截返回键） |

### 在线更新站（已发布）

- 在线访问（可直接分享给别人）：https://workbuddy.link/p/nizVzFrt9IuoesLay9Hz5C
- 编辑态（可继续改内容）：https://www.workbuddy.cn/space/d/nizVzFrt9IuoesLay9Hz5C
- 源码：`web/index.html`（App 已内置该地址，`AppConfig.updateUrl`）

> 资料库发布页是前端渲染的，App 直接 HTTP 拉取拿到的是 JS 外壳，读不到内嵌 JSON。
> 因此强制更新改由**内置版本号兜底**：发版时同步 `AppConfig.latestVersionCode`，
> 旧版本 App 启动即强制提示更新，无需任何外部服务。
> 若后续把 `web/index.html` 部署到静态托管，把地址填进
> 「设置 → 关于 → 检查更新」即可启用远程通道。

### 更新站（web/index.html）

`web/index.html` 是一份可直接部署的静态发布页：包含版本信息、更新日志、安装包说明。
页面内嵌：

```html
<script id="miu-update" type="application/json">
{ "versionCode": 14, "versionName": "1.0.5", "notes": ["…"], "url": "…" }
</script>
```

把它放到任意静态托管（GitHub Pages / Vercel / 对象存储）后，在 App 的
「设置 → 关于 → 检查更新」里填入该地址即可；App 会优先按 JSON 解析，
失败时用正则提取上面这段 `<script>`。

### 1.0.4 数据保留加固

| 措施 | 说明 |
| --- | --- |
| 签名固化 | 把 debug keystore 复制进工程（`android/app/miu-debug.keystore`），`build.gradle.kts` 的 release 固定用它签名。证书指纹 `929a56a8…` 与 1.0.0~1.0.3 完全一致，覆盖安装不需要卸载 |
| 双写备份 | 收藏 / 最近播放 / 歌单每次写入都同时写一份 `*.bak`，主键为空或损坏时自动回退备份读取 |
| 逐条解析 | 单条 JSON 损坏只跳过这一条，不会清空整个列表 |
| 主题持久化 | 浅色 / 深色写入 `settings.themeMode`，升级后保持上次选择 |

## 6. 已知限制

1. **酷我（kw）搜索**未内置公开接口，UI 中不展示该音源的搜索入口；取流能力仍由 LX 脚本声明。
2. **汽水**搜索依赖 MusicFree 插件，接口变动需更新插件地址（`AppConfig.qishuiPluginUrl`）。
3. JS 沙箱只实现了插件常用的 Node API 子集，若插件依赖 `crypto.subtle`、`zlib`、`cheerio` 复杂选择器会报「未内置」。
4. 插件执行在 UI 线程的同步引擎内，搜索为单次请求，暂未做多音源并发聚合。
5. 未接入 `audio_service`，锁屏 / 通知栏控制需要后续扩展。
6. 远端脚本与插件均由第三方提供，可用性不受本项目控制。

---

## 7. 免责声明

本项目仅用于 Flutter 技术学习与插件协议研究，所有音频、歌词、封面均来自第三方接口，不存储任何版权内容。请勿用于商业用途，并遵守各平台服务条款。


## 多端形态（Pad / TV / 车机 / Windows）

同一份业务内核，衍生四个分支，只在「外壳」层分叉：

| 分支 | 形态标记 | 包名 | 入口 |
|---|---|---|---|
| 手机版 | `phone` | `com.miumusic.miu_music` | 底部导航 |
| 平板版 | `pad` | `...miu_music.pad` | 侧边栏导航 + 主内容 + 底部迷你播放条（横竖屏自适应） |
| TV 版 | `tv` | `...miu_music.tv` | 128dp 大图标栏 + 遥控器焦点 + 大播放条 |
| 车机版 | `car` | `...miu_music.car` | 横屏 + 顶部大页签 + 右侧固定播放面板 |
| Windows | `desktop` | 同手机 | 窗口 1280×820 + 侧栏 + 键盘快捷键 |

构建：`bash miu_release/build_forms.sh pad|tv|car|all`，详见
[docs/PLATFORMS.md](docs/PLATFORMS.md)。

### 下载（v1.362 / b2190）

- 平板版：https://share.feijipan.com/s/J9yTFYIB
- TV 版：https://share.feijipan.com/s/hfyTFcno
- 车机版：https://share.feijipan.com/s/jhyTF8dR

### Windows exe

已构建好，可直接下载：

- 安装包：https://share.feijipan.com/s/7uyT6HoO （18.2 MB）
- 免安装 zip：https://share.feijipan.com/s/YJyT6MfQ （21.7 MB）


```bat
build_windows.bat
```

产出 `dist\QiYin-Music-1.362-x64-Setup.exe`（单文件安装包）与便携 zip。
Flutter 无法从 Linux 交叉编译 Windows，所以 exe 必须在 Windows 主机或
GitHub Actions（`.github/workflows/build-windows.yml`）上构建。
