# Bix - 越过边界，隐去来路。

Bix（Bit + X）是一款纯 Swift/AppKit 原生 macOS 代理客户端。它基于 NodeX 的原生客户端与 Go 内核适配层继续演进，直接复用 Mihomo，不加载 TypeScript 界面或 WebKit。

## 为什么单独维护这个仓库

维护这个仓库主要是为了解决两件事：

1. **性能优化**：用纯 Swift/AppKit 原生界面替代 WebKit/JavaScript 界面层，将 Go 内核静态内嵌，降低常驻内存与空闲 CPU 占用；配置与内核状态使用 AES-256-GCM 加密落盘。
2. **功能补齐**：补齐菜单栏面板（流量概览、出站模式、三级订阅→策略组→节点选择、节点测速、系统代理/TUN 模式/自启动快捷开关）、原生订阅与 Flybit 账号、规则管理/测试、链式节点、流量统计与日志、自动更新检测等 macOS 端体验。

本仓库只维护 macOS 原生端所需代码，不修改其他平台实现。早期以上游 fork 的分支方式开发，现已独立为单独仓库，只保留 `dev` 与 `macos` 两个分支。

## 贡献与分支

- **`dev`**：开发集成分支。**所有 PR 请提交到 `dev`**，由维护者审核后合并；请不要直接向发布分支提交功能改动。
- **`macos`**：产品发布分支，由维护者将 `dev` 中已验证的改动合并后发布。

## 功能

- **原生主窗口**：毛玻璃侧栏与六个页面——首页、节点、订阅、规则、日志与统计、设置。侧栏左下角分两栏显示「内核」与当前订阅的状态：内核灯综合内核是否接管流量（系统代理或 TUN 开启）与所选节点连通性——停止或启动失败红色、未接管红色、运行中直连绿色、节点测速失败/超时橙色「节点异常」、内核与节点正常绿色；右栏显示当前订阅名与原有连接状态。
- **首页**：自上而下三个胶囊，子标题分别为「连接」「流量」「活跃连接」。「连接」包含状态、启停、出站模式、系统代理、TUN 模式，状态下方与菜单栏「当前策略」同源；未开启 TUN 模式且已连接时，底部显示终端代理命令的使用说明、完整命令与复制按钮。「流量」为与上方等宽的细长胶囊，三段铺满：上传（速率+累计）、下载（速率+累计）、本次连接累计流量。「活跃连接」默认收起显示连接数，点击展开分页明细（每页 5 或 10 条，设置可改）。
- **菜单栏面板**：图标常驻；顶部是 Bix 状态行（指示灯、名称、启停按钮），左上角状态灯与主窗口左下角「内核」灯同源同色；其下是出站模式胶囊；面板内实时速率、今日流量、订阅流量与到期、当前策略、连接数、本地端口、内存与运行时间等信息可逐项开关；活跃连接可在「关闭 / 活跃连接数 / 活跃连接列表（1/3/5 条）」之间切换，列表列出仍在活动表里的连接（已断开的不显示，空闲的连接速率显示 0、排在后面），按上传+下载的实时速率之和从高到低排序（速率相同时按累计总流量），标题后紧跟与首页同源的活跃连接数徽标，每行显示目标域名与上传、下载速率，点击跳到首页对应连接；三级节点三列并排选择与延迟徽标（直连模式下隐藏「订阅与节点」入口）；第三列提供“节点测速（全部）”按钮；选择后不立即关闭，关闭后重置侧栏；快捷添加规则及独立显示开关；「订阅与节点 / 为当前 App 或 URL 添加规则 / 复制终端代理命令」收在同一个与上方同款的胶囊里；快捷开关区域可独立显示系统代理、TUN 模式与自启动开关，快捷开关与「打开主窗口 / 退出 Bix」各自收在同款胶囊里（没有可见项时不渲染空胶囊）；面板高度随内容自适应，超出部分在面板内滚动。
- **订阅**：支持「订阅链接」「Flybit 账号」「本地文件」三种来源；来源徽标与筛选；同订阅去重（手动导入的链接若与某条账号订阅相同，只同步该订阅的配置，不新增也不改来源）。链接类与已绑定账号的账号订阅都可编辑名称和链接（下载成功才原子替换，失败保留旧配置；账号订阅下载失败也会保存新链接并标记同步失败，可稍后重新登录获取或重置）；账号类绑定站点 + 账号 id，卡片说明行显示绑定账号。每张卡片显示是否选中与同步状态（同步正常 / 同步失败 / 未同步 / 同步中），失败原因写在说明行；账号订阅同步失败时出现「重新登录获取链接」，已绑定账号的还可随时「重置订阅链接」。支持定时更新与自动重连。
- **Flybit 账号**：原生 URLSession 登录、图形验证码与两步验证。**不保存登录状态**：令牌只在弹窗内存中用于当场获取订阅链接，关闭弹窗或重启后不保留；账号订阅之后的刷新与自动更新直接按保存的链接下载，不再依赖账号接口。只有三种场景需要登录：首次添加、重新登录获取链接、重置订阅链接；重置会先调用站点的重置订阅链接接口，再取新链接替换本地订阅。支持多个账号（同站点或不同站点），按「站点 + 账号 id」绑定，响应缺少账号 id 时拒绝绑定；用错账号、链接已被其他账号绑定等情况会提示对应订阅名称与绑定账号且不改数据。登录表单的订阅名称只用于列表显示，留空使用站点名，不会改变已订阅的名称。登录凭据可保存进系统登录钥匙串（固定服务名 `io.github.zzgb.bix`，不按站点/服务商区分，多个面板的账号共用同一列表）：登录成功后会询问是否保存（已保存过的账号静默更新），下次聚焦账号/密码框时提示已保存账号，点击后经触控 ID（或系统密码）验证再自动填入。只保存账号密码，登录令牌与会话仍不落盘。
- **规则**：配置规则 / 最终规则 / 规则测试；自定义规则增删改、排序、启停、命中次数与命中通知；内置规则集批量展开为独立规则；本地文件与远端规则导入；最终规则分页、实时命中与规则测试。自定义规则是用户级全局配置，加密保存在用户目录（Application Support 下的加密状态记录），不隶属于任何订阅，删除或更换订阅都不丢失；首次升级会把旧版按订阅保存的规则迁移过来。即使没有订阅也可管理自定义规则，最终规则仍来自当前订阅。自定义规则热应用后，新连接按新规则分流；已建立的 TCP 连接中出口会改变的部分会被断开重连（不改变出口的连接保持不动），UDP 分流同步刷新，命中统计不会被内部判断污染。
- **链式节点**：独立管理与配置编译，前置支持真实节点、同订阅策略组、已启用链式节点及手动 HTTP/SOCKS5；出口必须是真实节点或手动 HTTP/SOCKS5；循环/重名/自引用校验，最多嵌套 128 层。
- **节点测速**：设置中可修改测速网址与超时；节点页可按组或全部测速；菜单第三级节点列表提供“节点测速（全部）”并显示每个节点延迟。连接后（规则/全局模式且系统代理或 TUN 已开启）会自动探测当前所选节点：连接或切换节点后立即测一次，之后按设置间隔复测（可在设置中与自动更新订阅一起调整，选项 1/2/5/10/15/30/60 分钟，默认 1 分钟、最低 1 分钟）；自动测得的延迟/超时直接显示在节点页和菜单第三级节点的延迟徽标上，并用于状态灯判断（失败/超时显示橙灯「节点异常」）。节点页只操作当前订阅，切换订阅请前往订阅页；直连模式下不使用策略组，节点页不展示策略组与节点、不能切换节点。
- **日志与统计**：统计可按全部订阅或单个订阅查看；删除订阅后其历史流量仍保留，下拉中以「原名（已删除）」列出可继续查看，「全部订阅」聚合本地全部历史（含已删除订阅）；保存时长可在设置中选 7/30/90/180 天。运行日志默认按时间倒序（最新在前）分页展示，可切换为时间正序，支持按级别筛选；设置与日志页清空数据前均需二次确认。
- **退出与重开**：连接状态下退出 App 会先关闭系统代理、拆除 TUN 并停止内核，代理不会继续监听；状态会被记录，下次打开自动恢复连接并按原偏好重新接管网络。若退出前已手动断开，下次打开保持未连接。
- **检查更新**：设置 → 关于可手动检查 GitHub Release 最新版本，检查到发布后可「打开 GitHub 发布页」；发现新版本后「版本」右侧显示 NEW 徽标；默认每 24 小时自动检查（可在设置中关闭或选 6/12/24/48 小时间隔），发现新版本会发一条系统通知（同一版本只通知一次，不弹窗打断）；通过 Homebrew 安装时，还会额外提供「复制更新命令」按钮（复制的内容是 `brew update && brew upgrade --cask bix`）。
- **设置与快捷键**：`Cmd+,` 打开设置（分为「菜单栏」「通用」「关于」三个分类）；菜单栏左键、右键点击可分别设为「显示菜单」或「显示主窗口」（默认左键菜单、右键主窗口），双击菜单栏图标始终打开主窗口；菜单栏快捷开关区域可独立显示/隐藏系统代理、TUN、自启动；活跃连接每页 5/10，统计保存 7/30/90/180 天，节点自动测速间隔最低 1 分钟，清空日志/统计需确认。
- **提示与通知**：操作结果与规则命中统一复用 macOS 系统通知（右上角横幅，应用在前台也显示）；通知权限被拒绝、被撤销或提交失败时自动退回应用内右上角的兜底提示。设置 → 通用可查看通知授权状态，并通过「请求授权 / 重新授权」或「打开系统通知设置」重新开启（已拒绝时系统不再自动弹框，会直接打开系统通知设置）。错误类通知带提示音。表单校验与下载失败等需要在弹窗内处理的原因直接显示在对应弹窗内，成功关闭弹窗后只发一条通知，不再在主窗口或菜单里层层叠提示条。
- **内存保护**：每 30 秒读取主进程 `phys_footprint`（客户端 + 静态链接的 Go 内核）；超过 180MB 清理明细缓存，超过 300MB 自动断开较早的活跃连接（每次最多 8 条）；设置页实时显示并可关闭。

## 界面预览

> 以下截图拍摄于 2027-01-02 的 Bix 开发版实机运行；订阅名、节点名、账号、订阅用量与到期、今日流量、活跃连接目标域名、来源域名、验证码等均已打码脱敏。

| 菜单栏面板 | 首页 |
| --- | --- |
| ![菜单栏面板](docs/screenshots/menu.png) | ![首页](docs/screenshots/home.png) |
| **节点** | **订阅** |
| ![节点](docs/screenshots/nodes.png) | ![订阅](docs/screenshots/subscriptions.png) |
| **Flybit 账号登录** | **规则** |
| ![Flybit 账号登录](docs/screenshots/login.png) | ![规则](docs/screenshots/rules.png) |
| **日志与统计** | **设置与自动更新** |
| ![日志与统计](docs/screenshots/statistics.png) | ![设置与自动更新](docs/screenshots/settings.png) |

## 隐私与本地加密

订阅、节点、规则等配置不再以明文 JSON 落盘：

- **客户端状态**（订阅配置、设置镜像等；不包含 Flybit 账号令牌或会话——登录状态不再保存，旧版本遗留的会话记录会在启动时清除）使用 **AES-256-GCM** 加密为 `.bin` 密文；256 位随机密钥保存在 `~/Library/Application Support/Bix Local State/state-key`（目录 0700、文件 0600）。旧版本在登录钥匙串里的密钥首次成功读取后会自动迁移为该密钥文件，此后启动不再访问钥匙串、不再重复弹授权。
- **内核配置**（`core-settings.json`、`route-mode.json`、`desktop-network.json`）使用由本机状态密钥经 HKDF 域分离派生的独立密钥加密为 `.enc` 密文；派生密钥仅经原生桥接传入内核内存，不落盘。
- **敏感原生状态**（用户级全局自定义规则、链式节点含手动代理凭据、离线选点、测速结果缓存）迁移至加密存储，不再保存在明文 UserDefaults 中；自定义规则与订阅配置分开保存，删除订阅不会删除它。
- 旧版本留下的明文 `.json` 在首次读取/启动时自动迁移为密文，校验成功后删除旧明文文件；配置目录权限 0700，密文文件权限 0600。
- 未加密范围：流量历史 SQLite 数据库、规则/GeoIP/GeoSite 等资源缓存、诊断与运行日志（这些不是订阅/凭据配置）。请勿把日志或配置目录随意发给他人。

## 安装与使用

### 方式一：Homebrew（推荐）

本仓库同时是 Homebrew tap（cask 位于 `Casks/bix.rb`），需要 Apple 芯片与 macOS 14 及以上：

```bash
brew tap Zzgb/bix https://github.com/Zzgb/Bix
brew install --cask bix
```

本 tap 是自建仓库且 cask 未经过 Apple 公证，Homebrew 默认会校验非官方 tap 的来源；如安装时提示不受信任，可先信任本 tap 再安装：

```bash
brew tap-info Zzgb/bix
# 或显式信任后安装
HOMEBREW_NO_INSTALL_FROM_API=1 brew install --cask Zzgb/bix/bix
```

之后有新版时：

```bash
brew update
brew upgrade --cask bix
```

`brew update` 不能省：它会刷新本仓库这个 tap，否则 brew 看不到新版本。

Homebrew 不会在后台自动更新应用，需要手动执行上面的命令；App 内「设置 → 关于」检测到新版本且当前为 Homebrew 安装时，会提供「复制更新命令」按钮。

### 方式二：下载 DMG

1. 从本仓库的 **Releases** 下载最新的 `bix-macos-arm64.dmg`。本仓库从 v1.2.6 起作为独立仓库发布，更早的版本（v1.0.0～v1.1.5）保留在归档仓库 [Zzgb/Bix-archived](https://github.com/Zzgb/Bix-archived) 的 Releases 中。
2. 打开 DMG，将 `Bix.app` 拖入「应用程序」。

### 首次使用

1. 首次打开若被 Gatekeeper 拦截，请在 Finder 中右键 →「打开」，或到「系统设置 → 隐私与安全性」允许打开。
2. 首次开启**系统代理**或 **TUN 模式**时，macOS 会弹出管理员授权，用于安装/更新特权助手 `io.github.zzgb.bix.mactun`。该助手只接受与宿主相同代码签名证书签发的程序。
3. 在「订阅」中添加自己的订阅或导入本地配置，回到「首页」启动连接并选择出站模式。账号来源的订阅首次添加需要登录一次以获取订阅链接；之后刷新与自动更新不再依赖登录。

> **签名说明**：发布包使用项目自签代码签名证书，**不是 Apple Developer ID，也没有经过 Apple 公证**。首次从网络下载可能需要手动允许打开；系统代理/TUN 助手校验的是项目证书指纹（见 `native/core-adapter/internal/mactun/signer.sha1`），不需要用户持有私钥。

最低系统要求：macOS 14 或更高版本；当前仅提供 Apple 芯片（arm64）版本。

## 云端签名构建

### Codemagic（推荐）

仓库根目录提供 `codemagic.yaml`，工作流 `bix-macos-signed` 会在 `mac_mini_m2` 上构建并签名 `bix-macos-arm64.dmg`：

1. 在 Codemagic 连接 GitHub 仓库 `Zzgb/Bix`；
2. 在 Environment variables 中创建环境变量组 **`bix-release`**，添加两个 **Secure** 变量：`MACOS_SIGNING_P12_BASE64`（`~/Library/Application Support/BixSigning/identity.p12` 的 Base64）与 `MACOS_SIGNING_P12_PASSWORD`（`p12pass-file` 内容）；
3. 启动 `Bix macOS 签名构建` 工作流，或推送 `v*` tag 自动触发；DMG 作为构建产物（Artifacts）输出。

### GitHub Actions（备用）

工作流：`.github/workflows/build-macos.yml`。

- **手动构建**：Actions →「构建 Bix macOS 客户端（签名）」→ Run workflow（仅 `arm64`）。完成后在该次运行页面下载 `bix-macos-arm64-signed` artifact（内含 `bix-macos-arm64.dmg`）。自动 tag 发布由 Codemagic 承担，GitHub Actions 仅在需要时手动触发。

云端签名需要在仓库 **Settings → Secrets and variables → Actions** 配置两个 Repository secrets（仓库迁移为独立仓库后需在新仓库重新配置一次）：

| Secret | 内容 |
| --- | --- |
| `MACOS_SIGNING_P12_BASE64` | PKCS#12 文件（含代码签名证书和私钥）的 Base64 |
| `MACOS_SIGNING_P12_PASSWORD` | 该 PKCS#12 的导出密码 |

仅维护者应配置这些 secrets。证书叶子证书的 SHA-1 必须与 `native/core-adapter/internal/mactun/signer.sha1` 完全一致，否则工作流会直接拒绝构建。可从已生成签名材料的机器上用 GitHub CLI 设置（命令在维护者本地执行，不要把私钥粘贴进仓库或聊天）：

```bash
base64 -i "$HOME/Library/Application Support/BixSigning/identity.p12" \
  | gh secret set MACOS_SIGNING_P12_BASE64 --repo Zzgb/Bix
gh secret set MACOS_SIGNING_P12_PASSWORD --repo Zzgb/Bix \
  < "$HOME/Library/Application Support/BixSigning/p12pass-file"
```

> `signer.sha1` 与私钥都属于发布凭证管理范围：私钥、.p12、密码文件永远不要提交到仓库；证书轮换后需同步更新 `signer.sha1` 并重新分发签名包。

## 本地开发构建

适用于需要自行修改代码的开发者。构建全部在本机完成，不需要完整 Xcode 或 CocoaPods，只需要：

- macOS 14+ 与 Xcode Command Line Tools（`swiftc`、`clang`、`codesign` 等）；
- Node.js 22+；
- Go 1.27（放在 `PATH`，或项目 `.cache/go-toolchain/bin/go` / `~/go-toolchain/bin/go`）。

首次生成本机开发签名材料（自签证书 `Bix Personal Signing` + 独立钥匙串，放在 `~/Library/Application Support/BixSigning`；同时会把本机证书指纹写入工作区 `native/core-adapter/internal/mactun/signer.sha1`）：

```bash
bash scripts/setup-macos-local-signing.sh
```

然后构建并签名：

```bash
bash scripts/build-macos-local.sh --arch arm64
```

产物为 `.cache/macos-packages/bix-macos-arm64.dmg`。其他开发者生成的本地证书与正式发布证书指纹不同：本地包的 helper 只信任本机证书，需要各自的管理员授权安装；提交改动时请勿把本机生成的 `signer.sha1` 变动一并提交，除非是在轮换正式证书。

## 源码结构

| 路径 | 内容 |
| --- | --- |
| `apps/macos-native/Sources/` | SwiftUI/AppKit 界面、状态层与功能实现 |
| `apps/macos-native/Bridge/` | 原生客户端使用的既有 Swift/ObjC 内核桥接与网络助手会话层 |
| `apps/macos-native/Resources/` | Info.plist、1024 AppIcon 主图、菜单栏模板图标 |
| `native/core-adapter/` | Go 内核适配层：Mihomo 配置/运行、加密配置存储、诊断、统计、规则追踪、`nodex-mactun` 助手与 `macosbind` 桌面绑定 |
| `scripts/` | 本机签名设置、Bix 原生构建脚本、签名校验与打包 |
| `Casks/bix.rb` | Homebrew cask（本仓库兼作 tap），版本与 sha256 由 `scripts/build-macos-native.sh` 在构建时同步 |
| `.github/workflows/build-macos.yml` | GitHub Actions 云端签名构建（DMG）与 tag 发布 |

## 授权与来源

Bix 基于 NodeX 的上游代码与设计继续演进，并保留了上游授权与第三方声明。原创部分与包含的 GPL 组件（Mihomo、sing-tun、gVisor 等）的许可及来源说明详见 [LICENSE](LICENSE)、[THIRD_PARTY_LICENSES](THIRD_PARTY_LICENSES)、[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) 与 [内核来源说明](native/core-adapter/SOURCES.md)。对外分发安装包时请同时遵守相应 GPL 源码提供义务。

![powered by dsh](https://img.shields.io/badge/powered%20by-dsh-555)
