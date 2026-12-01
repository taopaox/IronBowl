# 研发工具箱插件（`DevToolsPlugin`）

`DevToolsPlugin`（`Packages/DevToolsPlugin`）归入主窗口左侧栏「研发」分组，提供本地服务一键启停面板、本地监听端口管理、轻量 HTTP / cURL 重放调试器、Hosts 环境安全切换与常用离线开发转换工具，避免把公司内部报文或 Token 粘贴到未知在线网站。

## 模块组成

| 文件 | 核心符号 | 职责 |
| :--- | :--- | :--- |
| `DevToolsPlugin.swift` | `DevToolsPlugin`, `DevToolsModel`, `DevToolsTab`, `DevToolsOfflineSubTab` | 插件入口（`id = "devtools"`，`sidebarSection = "研发"`），聚合开发目录、本地服务、HTTP 重放与 Hosts 分组状态，提供 `devtools.services` / `devtools.hosts` / `devtools.ports` 菜单栏项、命令面板入口、首页卡片与设置页 `devtools.settings`；监听 `.ironBowlReplayCurlInDevTools` 从剪贴板历史一键导入 cURL，并在停用或退出时同步清理本地服务进程树 |
| `LocalServiceManager.swift` | `LocalServiceConfig`, `LocalServiceDetector`, `LocalServiceProcessTree`, `LocalServiceRuntime`, `LocalServiceManager` | 本地服务配置与环境变量解析、自动识别项目目录命令（`package.json` / `docker-compose` / `go.mod` / `Cargo.toml` / `pom.xml`）、`/bin/zsh -lc` 流式日志采集（ANSI 清理与 50ms 批量刷新）与基于 `ps -eo pid=,ppid=` 的进程树安全启停 |
| `HTTPReplayEngine.swift` | `CurlParser`, `HTTPReplayEngine`, `HTTPReplayRequest`, `HTTPReplayResponse`, `HTTPReplayHistoryItem`, `HTTPEnvVariable` | 离线多行/`$'...'` cURL 解析与格式化、独立 `.ephemeral` `URLSession` 重放（支持超时、禁重定向与可选自签名证书）、`{{key}}` 环境变量替换及 JSON 响应美化 |
| `HostsManager.swift` | `HostsProfile`, `HostsEntry`, `HostsValidationIssue`, `HostsDomainConflict`, `HostsFileProcessor`, `HostsSystemWriter` | Hosts 分组模型、IPv4/IPv6 格式校验与跨组域名冲突检查、基于 `# >>> IronBowl Hosts Managed Start/End >>>` 的非破坏性托管块合并，以及 `hosts-backups/` 自动备份与管理员提权安全写入 `/etc/hosts` 并刷新 DNS 缓存 |
| `PortScanner.swift` | `PortScanner`, `PortDirectoryMatcher`, `ListeningPortItem`, `GroupedListeningPort`, `PortPartition`, `PortGroupScope`, `DevDirectoryEntry`, `DevToolsKeys`, `PortActionError` | 解析 `/usr/sbin/lsof -nP -iTCP -sTCP:LISTEN -F pcnLu`、`lsof -d cwd` 与 `/bin/ps -ww` 参数，按进程工作目录或启动命令归入「我的开发目录」与「其他监听端口」分组，并支持安全终止进程（拒绝 `PID <= 1` 与自身进程） |
| `DevConverters.swift` | `DevConverters`, `TimestampInfo`, `DecodedJWTResult`, `DiffLine` | 离线纯函数：秒/毫秒时间戳互转、JWT Base64URL 解码与过期校验、Base64/URL/Unicode/SHA256/MD5/UUID 及公共前后缀剪枝 + 扁平缓冲区（超规模线性退化）行级文本 Diff（支持 `computeLineDiffAsync` 异步执行） |
| `Views/LocalServicesView.swift` | `LocalServicesView`, `LocalServiceEditorSheet` | 双栏本地服务面板：服务列表与运行状态、预期端口冲突检测（「释放并启动」）、实时日志控制台（搜索与自动滚底）及项目命令自动探测编辑器 |
| `Views/HTTPReplayView.swift` | `HTTPReplayView` | 轻量 HTTP / cURL 重放界面：收藏与最近 30 条历史、cURL 导入/导出、剪贴板历史 cURL 快捷下拉、环境变量浮层、JSON 自动美化、前后两次响应一键 Diff 对比与 Bearer JWT 一键解析 |
| `Views/HostsView.swift` | `HostsView` | 双栏 Hosts 环境切换工作区：分组启用开关与「仅用此组」/「全部关闭」快切、语法校验与域名冲突横幅、系统 `/etc/hosts` 实时差异预览及管理员授权应用按钮 |
| `Views/DevToolsMainView.swift` | `DevToolsMainView`, `DevToolsSettingsView` | 顶栏主切换（本地服务 / 端口管家 / HTTP / cURL / Hosts 切换 / 离线转换），端口管家支持「全部分组 / 我的开发目录 / 其他端口」筛选、目录管理浮层与「存为服务」联动；离线转换整合时间戳、JWT、编解码与文本对比子面板；设置页支持配置开发目录与常用关注端口 |

## 设置键（`DevToolsKeys`）

- `devtools.watchedPorts`：常用关注开发端口列表（默认 `[3000, 5173, 8000, 8080, 8888]`）。
- `devtools.devDirectories`：用户额外自定义的本地开发目录列表（默认 `[]`，与禅道仓库根目录 `git.root` 及代码仓库 `workspace.extraRepos` 共同参与「我的开发目录」端口检查分组）。
- `devtools.localServices`：本地服务启停配置列表（默认 `[]`，存储名称、工作目录、启动命令、预期端口与逐行环境变量）。
- `devtools.httpSavedRequests` / `devtools.httpRecentHistory` / `devtools.httpEnvVariables`：HTTP 收藏请求、最近 30 条重放记录与 `{{key}}` 环境变量列表。
- `devtools.hostsProfiles`：Hosts 环境分组配置列表（默认 `[]`，仅启用组写入托管区，关闭即无损还原）。
