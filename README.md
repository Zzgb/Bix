# Bix - 越过边界，隐去来路。

Bix（Bit + X）是一款纯 Swift/AppKit 原生 macOS 代理客户端。它基于 NodeX 的原生客户端与 Go 内核适配层继续演进，直接复用 Mihomo，不加载 TypeScript 界面或 WebKit。

## 为什么单独维护 macOS 分支

维护这个分支主要是为了解决两件事：

1. **性能优化**：用纯 Swift/AppKit 原生界面替代 WebKit/JavaScript 界面层，将 Go 内核静态内嵌，降低常驻内存与空闲 CPU 占用；配置与内核状态使用 AES-256-GCM 加密落盘。
2. **功能补齐**：补齐菜单栏面板（流量概览、出站模式、三级订阅→策略组→节点选择、节点测速、系统代理/TUN 模式/自启动快捷开关）、原生订阅与 Flybit 账号、规则管理/测试、链式节点、流量统计与日志、自动更新检测等 macOS 端体验。

本分支只维护 macOS 原生端所需代码，不修改其他平台实现。

## 贡献与分支

- **`dev`**：开发集成分支。**所有 PR 请提交到 `dev`**，由维护者审核后合并；请不要直接向发布分支提交功能改动。
- **`macos`**：产品发布分支，由维护者将 `dev` 中已验证的改动合并后发布。
- **`main`**：保留上游/原始主分支内容，不用于 Bix 开发。

## 功能

- **原生主窗口**：毛玻璃侧栏与六个页面——首页、节点、订阅、规则、日志与统计、设置。
- **首页**：自上而下三个胶囊，子标题分别为「连接」「流量」「活跃连接」。「连接」包含状态、启停、出站模式、系统代理、TUN 模式，状态下方与菜单栏「当前策略」同源；未开启 TUN 模式且已连接时，底部显示终端代理命令的使用说明、完整命令与复制按钮。「流量」为与上方等宽的细长胶囊，三段铺满：上传（速率+累计）、下载（速率+累计）、本次连接累计流量。「活跃连接」默认收起显示连接数，点击展开分页明细（每页 5 或 10 条，设置可改）。
- **菜单栏面板**：图标常驻；顶部是 Bix 状态行（指示灯、名称、启停按钮），其下是出站模式胶囊；面板内实时速率、今日流量、订阅流量与到期、当前策略、连接数、本地端口、内存与运行时间等信息可逐项开关；活跃连接可在「关闭 / 活跃连接数 / 活跃连接列表（1/3/5 条）」之间切换，列表列出仍在活动表里的连接（已断开的不显示，空闲的连接速率显示 0、排在后面），按上传+下载的实时速率之和从高到低排序（速率相同时按累计总流量），标题后紧跟与首页同源的活跃连接数徽标，每行显示目标域名与上传、下载速率，点击跳到首页对应连接；三级节点三列并排选择与延迟徽标（直连模式下隐藏「订阅与节点」入口）；第三列提供“节点测速（全部）”按钮；选择后不立即关闭，关闭后重置侧栏；快捷添加规则及独立显示开关；「订阅与节点 / 为当前 App 或 URL 添加规则 / 复制终端代理命令」收在同一个与上方同款的胶囊里；快捷开关区域可独立显示系统代理、TUN 模式与自启动开关，快捷开关与「打开主窗口 / 退出 Bix」各自收在同款胶囊里（没有可见项时不渲染空胶囊）；面板高度随内容自适应，超出部分在面板内滚动。
- **订阅**：支持「订阅链接」「Flybit 账号」「本地文件」三种来源；来源徽标与筛选；同订阅去重与账号优先；链接类可编辑名称和链接（下载成功才原子替换，失败保留旧配置），账号来源只读、仅可复制链接；支持定时更新与自动重连。每张订阅卡片显示两个含义不同的状态：是否选中，以及账号登录状态（账号类）或订阅同步状态（链接类，同步失败时在卡片上给出原因）。
- **Flybit 账号**：原生 URLSession 登录、图形验证码与两步验证、令牌续签；登录表单会读取登录钥匙串中该站点已保存的账号密码（只有一个账号时自动填入，多个账号时提供按钮选择），登录成功后写回钥匙串；登录成功自动获取并绑定订阅，登出后不复活旧会话。
- **规则**：配置规则 / 最终规则 / 规则测试；自定义规则增删改、排序、启停；内置规则集批量展开为独立规则；本地文件与远端规则导入；最终规则分页、实时命中与规则测试。
- **链式节点**：独立管理与配置编译，前置支持真实节点、同订阅策略组、已启用链式节点及手动 HTTP/SOCKS5；出口必须是真实节点或手动 HTTP/SOCKS5；循环/重名/自引用校验，最多嵌套 128 层。
- **节点测速**：设置中可修改测速网址与超时；节点页可按组或全部测速；菜单第三级节点列表提供“节点测速（全部）”并显示每个节点延迟。节点页只操作当前订阅，切换订阅请前往订阅页；直连模式下不使用策略组，节点页不展示策略组与节点、不能切换节点。
- **日志与统计**：统计可按全部订阅或单个订阅查看；保存时长可在设置中选 7/30/90/180 天；运行日志分页展示，支持按级别筛选；设置与日志页清空数据前均需二次确认。
- **退出与重开**：连接状态下退出 App 会先关闭系统代理、拆除 TUN 并停止内核，代理不会继续监听；状态会被记录，下次打开自动恢复连接并按原偏好重新接管网络。若退出前已手动断开，下次打开保持未连接。
- **检查更新**：设置 → 关于可手动检查 GitHub Release 最新版本，检查到发布后可「打开 GitHub 发布页」；发现新版本后「版本」右侧显示 NEW 徽标；默认每 24 小时自动检查（可在设置中关闭或选 6/12/24/48 小时间隔），发现新版本会发一条系统通知（同一版本只通知一次，不弹窗打断）；通过 Homebrew 安装时，还会额外提供「复制更新命令」按钮（复制的内容是 `brew update && brew upgrade --cask bix`）。
- **设置与快捷键**：`Cmd+,` 打开设置（分为「菜单栏」「通用」「关于」三个分类）；菜单栏快捷开关区域可独立显示/隐藏系统代理、TUN、自启动；活跃连接每页 5/10，统计保存 7/30/90/180 天，清空日志/统计需确认。
- **内存保护**：每 30 秒读取主进程 `phys_footprint`（客户端 + 静态链接的 Go 内核）；超过 180MB 清理明细缓存，超过 300MB 自动断开较早的活跃连接（每次最多 8 条）；设置页实时显示并可关闭。

## 界面预览

> 截图来自 Bix v1.1.5 实机运行；订阅名、节点名、账号邮箱、订阅用量与到期、今日流量、活跃连接目标域名、来源域名等均已打码脱敏。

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

- **客户端状态**（订阅配置、设置镜像、账号会话等）使用 **AES-256-GCM** 加密为 `.bin` 密文；256 位随机密钥保存在 `~/Library/Application Support/Bix Local State/state-key`（目录 0700、文件 0600）。旧版本在登录钥匙串里的密钥首次成功读取后会自动迁移为该密钥文件，此后启动不再访问钥匙串、不再重复弹授权。
- **内核配置**（`core-settings.json`、`route-mode.json`、`desktop-network.json`）使用由本机状态密钥经 HKDF 域分离派生的独立密钥加密为 `.enc` 密文；派生密钥仅经原生桥接传入内核内存，不落盘。
- **敏感原生状态**（自定义规则、链式节点含手动代理凭据、离线选点、测速结果缓存）迁移至加密存储，不再保存在明文 UserDefaults 中。
- 旧版本留下的明文 `.json` 在首次读取/启动时自动迁移为密文，校验成功后删除旧明文文件；配置目录权限 0700，密文文件权限 0600。
- 未加密范围：流量历史 SQLite 数据库、规则/GeoIP/GeoSite 等资源缓存、诊断与运行日志（这些不是订阅/凭据配置）。请勿把日志或配置目录随意发给他人。

## 安装与使用

### 方式一：Homebrew（推荐）

本仓库同时是 Homebrew tap（cask 位于 `Casks/bix.rb`），需要 Apple 芯片与 macOS 14 及以上：

```bash
brew tap Zzgb/bix https://github.com/Zzgb/Bix
brew install --cask bix
```

之后有新版时：

```bash
brew update
brew upgrade --cask bix
```

`brew update` 不能省：它会刷新本仓库这个 tap，否则 brew 看不到新版本。

Homebrew 不会在后台自动更新应用，需要手动执行上面的命令；App 内「设置 → 关于」检测到新版本且当前为 Homebrew 安装时，会提供「复制更新命令」按钮。

### 方式二：下载 DMG

1. 从本仓库的 **Releases** 下载最新的 `bix-macos-arm64.dmg`。
2. 打开 DMG，将 `Bix.app` 拖入「应用程序」。

### 首次使用

1. 首次打开若被 Gatekeeper 拦截，请在 Finder 中右键 →「打开」，或到「系统设置 → 隐私与安全性」允许打开。
2. 首次开启**系统代理**或 **TUN 模式**时，macOS 会弹出管理员授权，用于安装/更新特权助手 `io.github.zzgb.bix.mactun`。该助手只接受与宿主相同代码签名证书签发的程序。
3. 在「订阅」中添加自己的订阅或导入本地配置，回到「首页」启动连接并选择出站模式。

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

云端签名需要在仓库 **Settings → Secrets and variables → Actions** 配置两个 Repository secrets：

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
