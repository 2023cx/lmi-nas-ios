# 掌纳思 · iOS 客户端

全原生 SwiftUI 客户端，直接对接 掌纳思 的四个 Python 服务（控制台 / 相册 / 影音 / 网盘），
不依赖任何第三方库，也不内嵌 WebView。

```
ios/
├── project.yml              # XcodeGen 工程描述（.xcodeproj 是生成物，不入库）
├── build.sh                 # macOS 上一键出未签名 IPA
├── tools/gen_icon.py        # 程序化生成 1024 图标（无 alpha，37 行绘图逻辑）
├── Config/
│   ├── Info.plist           # 局域网权限 / ATS / 后台音频
│   └── PalNas.entitlements  # 空权限，给免费自签留最大兼容
└── PalNas/
    ├── Sources/
    │   ├── App.swift            # 入口 + TabView
    │   ├── Core/                # 配置、Keychain、API、局域网发现、图片缓存
    │   └── Views/               # 连接 / 概览 / 文件 / 相册 / 影音 / 网盘 / 设置 / 系统更新
    └── Resources/Assets.xcassets
```

## 为什么不能在这台 Windows 上直接出 IPA

iOS 的二进制是 arm64 Mach-O，链接需要 iOS SDK，图标要 `actool` 编成 `Assets.car`，
最后还要 `codesign` / `ldid`。这三样只存在于 macOS 的 Xcode 里，没有官方 Windows 版。
所以流程是「写好工程 → 借一次 macOS 编译 → 你在 Windows 上签名安装」。

## 出包方式

### 推荐：一条命令跑完（不用 Mac、不用碰网页）

```bash
python ios/ci/make_ipa.py --token ghp_xxxxxxxx
```

它会自动完成整条链路：组装干净工作树（27 个文件 / 156 KB，避开 1.3G 的设备备份目录）
→ 新建私有仓库 `<你的账号>/lmi-nas-ios` → 推送 → 等 GitHub 的 macOS 机器编译
→ 把 `PalNas-unsigned.ipa` 下载到 `ios/build/`，并打印大小和 SHA256。

编译失败时会自己下载 Actions 日志，把 `error:` 行和失败步骤打出来，不用去网页翻。

| 参数 | 说明 |
|---|---|
| `--token` | GitHub PAT，需 `repo` + `workflow`（或用环境变量 `GITHUB_TOKEN`） |
| `--repo owner/name` | 复用已有仓库，不填则用 `lmi-nas-ios` |
| `--public` | 建公开仓库：Actions 完全免费不限量。私有库 macOS runner 按 10 倍计费，2000 分钟额度约够 40-50 次构建 |
| `--timeout 60` | 排队久时放宽等待，默认 35 分钟 |

token 只用于当次 push，不写进 `.git/config`；所有输出都做了脱敏，git 报错也不会打印它。

实测一次完整跑通约 **76 秒**（含建仓库、推送、macOS 编译、下载）。

### 备选一：手动先推仓库

这个项目目录有 1.3G（`device-backup/`、`out/` 都是设备镜像），不用全推。
在 GitHub 新建一个空仓库（Private 也行），然后：

```bash
cd k30pro-linux-dualboot-1.0.0
git init
git add ios .github/workflows/ios-ipa.yml .gitignore
git commit -m "add iOS client + IPA workflow"
git branch -M main
git remote add origin git@github.com:<你的账号>/<仓库名>.git
git push -u origin main
```

只提交 `ios/`、`ios-ipa.yml`、`.gitignore`，加起来不到 300KB，几秒就推完。
（仓库里的 `ci.yml` 是给 NAS 端脚本做 shellcheck 的，这里不推，免得空跑失败；
`.gitignore` 里已经忽略 `out/`、`device-backup/`、`_backup/`、`*.ipa`。）

### 备选二：网页点一次 Run

仓库里已经带好 `.github/workflows/ios-ipa.yml`：

1. 把仓库推到自己的 GitHub（私有库也行）。
2. Actions 里手动跑一次 `iOS IPA`，或者往 `ios/**` 推一次提交自动触发。
3. 跑完在 Artifacts 下载 `PalNas-unsigned-ipa`，解压得到 `PalNas-unsigned.ipa`。

runner 是 `macos-latest`（Xcode 版本随镜像走）。产物是**未签名** IPA，里面已经是
ad-hoc 签名的 arm64 包，签名工具可以直接重签。

### 备选三：本地 Mac

```bash
brew install xcodegen
cd ios
./build.sh          # 生成工程 → 归档 → 打未签名 IPA
```

脚本做的事和 CI 完全一样。想手动来一遍：

```bash
xcodegen generate
xcodebuild -project PalNas.xcodeproj -scheme PalNas \
  -configuration Release -sdk iphoneos \
  -destination 'generic/platform=iOS' \
  -archivePath build/PalNas.xcarchive archive \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY=""
mkdir -p build/Payload && cp -R build/PalNas.xcarchive/Products/Applications/PalNas.app build/Payload/
cd build && zip -qry PalNas-unsigned.ipa Payload
```

有付费开发者账号的话，把最后两步换成 Xcode 的 `Product > Archive > Distribute App`（Ad Hoc）更省事。

## 相册自动备份（iOS 端）

- 入口：**相册页右上角**的上传图标，或 设置 → 相册自动备份。
- 引擎：`PalBackup`（PhotoKit）。本地用 `localIdentifier|宽x高|修改时间` 记已备份，
  新照片按 20 张一批取原图算 SHA1 → `/api/backup/check` 判重 → 只传缺的，并带 `X-Sha1` 让服务端二次去重。
- 后台：注册 `BGProcessingTask`（6 小时一次，`requiresNetworkConnectivity`）。
  系统调度不保证准时，所以 App 每次启动还会补跑一次增量。
- 需要 `NSPhotoLibraryUsageDescription`（已在 `Config/Info.plist`）和
  `UIBackgroundModes: processing` + `BGTaskSchedulerPermittedIdentifiers`。
- 备份落到 NAS 的 `photos/手机备份/<设备名>/`，与安卓端同一个目录结构、同一套去重规则。

## 签名安装（免费 Apple ID）

产物 `ios/build/PalNas-unsigned.ipa` 是未签名包，任何签名工具都能直接重签。

拿到 IPA 后，Windows 上可以任选一个：

| 工具 | 说明 |
|---|---|
| **Sideloadly** | 最省事，填 Apple ID 后拖入 IPA 即可，自动处理 7 天有效期 |
| **AltStore / SideStore** | 需要装 AltServer（Windows 版有），能自动后台续签 |
| **爱思助手** | 图形化，选「IPA 签名」后安装 |

几个必须知道的点：

- 免费账号签出来的 App **7 天后过期**，需要重新签一次；同时最多 3 个自签 App。
- 首次安装后要在 **设置 → 通用 → VPN与设备管理** 里信任自己的开发者证书。
- Bundle ID 必须是全球唯一的，默认是 `com.lmi.nas.ios`；如果签名工具报冲突，
  改 `ios/project.yml` 里的 `PRODUCT_BUNDLE_IDENTIFIER`（比如加一串自己的后缀）再重新构建。
- iOS 14 起访问局域网必须授权，第一次连接会弹「是否允许访问本地网络」，**必须点允许**，
  否则扫描和登录都会超时。误点了拒绝就去 设置 → 隐私与安全 → 本地网络 里打开。
- 如果你的 iOS 版本在 TrollStore 支持范围内（一般 ≤ 17.0 的特定版本），也可以免签永久安装，
  这份 IPA 同样能用。

## 服务端要求

App 只做客户端，服务端保持原样即可，但注意：

1. 四个端口要能被手机访问：控制台默认 80，相册 8082，影音 8083，网盘 8084。
   连接成功后 App 会读 `/api/status` 里的 `ports` 自动校正，不用手填后三个。
2. 账号密码就是控制台那一套（`/etc/lmiweb.conf`）。默认 `admin / lmi2026`，建议先改掉。
3. 鉴权统一走 `?t=base64(user:pass)`（四个服务都支持），所以图片、视频、文件直链
   都不需要额外的 cookie 或 header，原生加载器可以直接用。

## 功能范围

已实现：

- 自动扫描 `/24` 网段发现 NAS（和安卓端同一套探测逻辑，探 `/api/default_cred`），也可手动填 IP
- 概览：主机名、运行时长、内存/数据盘进度、负载、温度、电量与充电功率、Wi-Fi、服务状态
- AI 助手：原生聊天窗口（流式回答、多会话、模型切换与在线下载、工具卡片与人工确认、权限开关、参数、导出）
- 文件：原生目录浏览、目录内筛选、图片全屏预览
- 相册：缩略图网格、无限分页、全屏翻页、收藏/取消收藏
- 影音：剧集与电影卡片、剧集详情与选集、AVPlayer 播放（支持 AirPlay、画中画、锁屏音频）
- 播放内核：内置 VLCKit（官方 SPM 包），自己解封装 + VideoToolbox 硬解，MKV / HEVC `hev1` / AV1
  都能直接播，只拉 `/media/<id>` 原文件，起播 1–2 秒，不折腾服务端转码；
  万一 VLC 也打不开，页面会给「换系统播放器再试」，那才走服务端 `-c copy` 换壳 + AVPlayer
- 网盘：目录浏览、全盘搜索、发起下载、下载任务进度
- 链接下载：设置页入口，内嵌 8086 页面（WKWebView）。内核来自开源项目 link-downloader（GPL-3.0），
  B站 / 抖音 / 快手 / 小红书都能解，8 档清晰度（带码率、预估大小、会员档位提示），
  合集自动展开选集，下完自动进影音库
- 设置：改控制台账号密码（会自动重启五个服务并同步本地凭证）、测试连接、断开重连、链接下载入口
- 系统更新：设置 →「系统更新」。版本号从 `nas.fush.top/api/check.php` 取（NAS 只报自己当前是几版）；
  App **不下载包**，「用浏览器打开」把下载链接交给 Safari；下完在「文件」里选包，
  本地校验 sha256 后按 4 MB 分片推给 NAS，装完 NAS 自动重启，App 会等到设备回来再报结果。
  与安卓端同一套接口（`/api/update/{status,begin,chunk,finish,apply}`），只写用户态文件

暂未实现（服务端也还没有对应接口）：

- 播放进度记忆 / 继续观看（需要服务端加 `progress` 表和 `/api/progress`）
- 文件上传与下载到本地（需要做后台传输和文件 App 集成）
- 相册人脸聚类、地图浏览
- 影音端的手动刮削（网页端已有，App 里只读展示）

## AI 助手（iOS 端）

与网页端同一套接口（`lmiweb :80` 上的 `/api/ai/*`），功能对齐：

- 流式回答，可随时停止；回答里的 Markdown（标题、列表、代码块）原生渲染，代码块可复制
- 多会话：新建、切换、左滑删除，标题自动取首句
- 模型：列出所有已配置模型，显示大小与「当前在用」；缺失的可直接下载并显示百分比进度；选中即切换（会重新加载，8–60 秒）
- 工具卡片：模型请求的系统动作渲染成卡片。只读动作自动执行；写操作与危险动作必须点「确认执行」，删改类标红
- 权限：15 项可逐项开关，改一项立即生效（存在 NAS 的 `/etc/lmi-ai-perms.json`）
- 参数：温度、最大长度、系统提示词
- 会随请求附带「当前实际运行的模型 + 可用动作」这些事实，并自动纠正历史里切换前留下的旧型号自称

前置条件：NAS 上已装好 `lmi-ai.sh` 与至少一个模型（网页端 AI 窗口能对话即可）。App 侧不需要额外配置。

## 版本

- 客户端 **1.0.9（build 10）**，最低 iOS 16.0，支持 iPhone 与 iPad
- 显示名**掌纳思**，包名 `com.palnas.app`（旧包 `com.lmi.nas.ios`，Keychain 读不到会自动回退旧 service，免重输密码）
- 1.0.1 设置页「系统更新」｜1.0.2 AI 联网搜索 / 抓网页｜1.0.5 修 `output` 为对象时的解析崩溃｜
  1.0.7 工具结果改内部回灌（不再冒充用户消息）｜1.0.8 技能入口（查看 / 编辑 / 导入 / 删除）｜1.0.9 品牌改名
