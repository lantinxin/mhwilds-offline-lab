# MHWilds Ascendance OBT — 本地服务复现（game preservation）

《Monster Hunter Wilds: Ascendance》公开测试（OBT）结束后，客户端因为拿不到官方服务器响应而无法进入游戏。
这个项目用**本地 TLS 服务桩**复现 OBT 期间的接口行为，让客户端的存档与内容在官方关服后仍可访问。

> 面向存档保存与协议研究。不包含游戏本体、不绕过 DRM、不分发任何 Capcom 资源。

> ### 📌 来源声明
>
> 本项目**源自** [**OranImp/mhwilds-offline-lab**](https://github.com/OranImp/mhwilds-offline-lab)
> （作者：OranImp），以其 MIT 许可为基础继续开发。
>
> 上游仓库已停止维护，本项目在此基础上做了大量修复与扩展（R1152 根因修复、HTTP/2 支持、
> 路由回退、手柄支持、多语言支持等）。原始版权声明 `Copyright (c) 2026 OranImp`
> 已按 MIT 要求在 [LICENSE](LICENSE) 中完整保留。
>
> 如果你要引用或二次分发本项目，请**同时注明上游来源**：
>
> ```
> 基于 OranImp/mhwilds-offline-lab (MIT) 修改
> https://github.com/OranImp/mhwilds-offline-lab
> ```

---

## ✅ 当前状态（2026-12-15）

**单人在线模式已完整跑通**，实测走通全流程无报错：

```
启动 → 选语言 → 选国家 → 用户协议 → 创建角色 → 登录 → 进大厅
     → 加载存档 → 进入游戏 → 接任务 → 进入任务场景 → 任务返回 → 保存
```

| 功能 | 状态 |
|---|---|
| 单人在线（含任务、保存） | ✅ **完整可用** |
| 创建私人大厅 | ⚠️ 卡在「正在连接中」 |
| 多人大厅 / 联机 | ❌ 协议层为专用服务器架构，非 P2P，无数据基础 |

> 路由共 **45 条**，覆盖登录 → 大厅 → 任务 → 结算全流程。
> 从零开始重置并完整跑通一次，见 [从头重置存档并完整测试](#从头重置存档并完整测试)。

---

## 为什么需要它

OBT 客户端有硬性的在线依赖，关服后表现为三类错误：

| 错误码 | 触发点 | 真实原因 |
|---|---|---|
| `R1118-0-0-FFFFFFFF` | 标题画面 | `GET /systems/<title>/<rev>/system.json` 取不到启动配置 |
| `ES_403` | 主页 / 大厅前 | ①`delivery_data` 里的 CDN banner 签名 URL 过期<br>②`hunter/profile/update` 返回的 **S3 预签名上传地址**过期（`X-Amz-Expires=600`） |
| `EA_19e1a` / `EA_19e615` | 建房间 / 进大厅 | WebSocket 通知通道建不起来，或会话建立失败被遣返 |

关键发现：**OBT 的有效期不存在客户端里，而在服务器下发的 JSON 中**。

```json
// system.json → custom_property (base64)
{ "is_review": false,
  "obt_info": { "env": 1, "start_time": 1796963400, "end_time": 1797310800 },
  "url": { "api":    "https://api.obt.wilds.monsterhunter.com",
           "notify": "wss://notify.obt.wilds.monsterhunter.com",
           "cdn":    "https://cdn.obt.wilds.monsterhunter.com" },
  "web": 6 }
```

把 `end_time` 改成 2050，客户端就永远认为 OBT 仍在进行中。

---

## 架构

```
游戏客户端
   │  hosts 重定向（13 个域名 → 本地回环）
   ▼
本地 TLS 桩 :443  ── HTTPS(自签 CA) ──► HTTP 路由 / WebSocket 桩
   │
   ├─ routes.json    按 host+method+path 回放录制的 msgpack 响应
   ├─ S3 通配        PUT/GET 一律 200（吃掉预签名上传）
   └─ WS 本地桩      101 握手 + 回显 Sec-WebSocket-Protocol: access_token + 回 pong
```

录制与回放分离：`--upstream-live` 时转发到真实服务器并全程录像；默认模式纯本地回放。

---

## 一站式入口：Start.cmd

不想记命令就双击 `_kit\Start.cmd`：

```
============================================================
  MHWilds Ascendance OBT  -  离站台 (Offline Kit)
============================================================

  状态:  桩 运行中 (PID 10620)   |   hosts 已配置   |   CA 已安装

  [1]  一键安装        生成证书、信任 CA、重定向 hosts
  [2]  启动            起桩并启动游戏
  [3]  停止            关闭桩
  [4]  状态检查        桩 / hosts / CA / 进程
  [5]  Steam 伪装      steamclient 模式启动 / 检查 / 卸载
  [6]  时间与 OBT      忽略时区与期限
  [7]  卸载            移除 hosts / CA
  [8]  打开日志目录
  [0]  退出
```

菜单顶部实时显示三项状态，进了就知道缺什么。

| 选项 | 实际做的事 |
|---|---|
| **1 一键安装** | 检查 Python/msgpack → 生成证书 → 装 CA（用户级，不弹 UAC）→ 写 hosts（弹一次 UAC） |
| **2 启动** | 前置校验 → 起桩（离线回放）→ 自检 4 个域名证书 → 拉起游戏 exe |
| **3 停止** | 关掉 443 上的桩进程 |
| **4 状态** | 桩/hosts/CA/进程/端口/hosts 条目/最近日志一次看全 |
| **5 Steam 伪装** | `steamclient` 模式（保留原版 DLL，推荐）的检查与启动；`regular` 模式（替换 DLL）保留为备选并带警告 |
| **6 时间与 OBT** | 体检 OBT 窗口、JWT 过期、响应里的时间窗口、Date 头；加 `-Fix` 一键修复 |
| **7 卸载** | 停桩 → 移除 hosts（UAC）→ 卸 CA → 可选卸 Steam 伪装 |

### 「时间与 OBT」具体做什么

关服后客户端会因为**时间窗口过期**拒绝进入，而且不同时区还会额外偏差几小时。这个选项做四件事：

1. **OBT 窗口**：检查 `system.json → custom_property.obt_info` 的 `start_time`/`end_time`，改成 2023-11 ~ 2050-01
2. **JWT 过期**：把 `rebe_token` 的 `exp` 推到远期（只改 payload，签名段保留）
3. **响应里的窗口字段**：递归扫描所有 msgpack 响应，把 `StartTime`/`EndTime`/`Expire*` 这类**窗口**字段安全化；`elapsed`/`duration`/`timeout` 这类**时长**字段不动
4. **Date 头**：确认桩返回真实 UTC 日期，避免客户端做时间同步校验时失败

窗口全部远期之后，客户端看到的时间要么是 2023 年之前开始、要么是 2050 年才结束，**与本地时区无关**。

---

## 快速开始

### 0. 环境

- Windows 10/11 x64，Python 3.11+
- `pip install msgpack h2 cryptography`

### 0.5 准备 Steam 模拟层（steamclient 模式）

官方关服后需要模拟 Steam 环境才能启动游戏。**注意用 `steamclient` 注入模式，
不要替换游戏的 `steam_api64.dll`**（替换会崩 `0xC0000005`）。

本仓库不分发这些二进制，需自行准备到 `_b\steam_emu\steamclient_mode\`：

```
steamclient.dll
steamclient64.dll
ColdClientLoader.ini
steamclient_loader_x32.exe
steamclient_loader_x64.exe
GameOverlayRenderer.dll        （建议一并放入）
GameOverlayRenderer64.dll      （建议一并放入）
```

来源：[gse_fork releases](https://github.com/alex47exe/gse_fork) 的
**experimental steamclient 构建**。放好后把 `ColdClientLoader.ini` 里的
`Exe` / `ExeRunDir` 改成你的游戏路径、`AppId` 保持 `3065170`。

完整说明见 [脱离 Steam 启动](#脱离-steam-启动)。

### 1. 生成并信任证书

```powershell
python _b/certs/make_certs.py
# 装进当前用户根证书存储（不需要管理员）
certutil -addstore -user Root "_b\certs\ca\rootCA.crt"
```

### 2. 重定向域名

```powershell
# 需要管理员
powershell -ExecutionPolicy Bypass -File "_b\tools\install_hosts.ps1"
```

把 13 个 `*.rebe.capcom.com` / `*.playfabapi.com` / `*.obt.wilds.monsterhunter.com` /
`obt-ascendance-hunter-profile.s3.*` 指向本地桩。

> 加速器（迅游 / 部分 Clash 配置）会在启动时重写 hosts。被改掉就用
> `_b\tools\hosts_guard.ps1` 守护，每 3 秒自检恢复。

#### 绑定地址与 443 端口

hosts 只能把**域名映射到 IP，改不了端口**，客户端请求的是 `https://…:443`，
所以桩必须占 443。地址集中在 `_b/stub/bind.conf` 一行里配置：

```
0.0.0.0 443
```

`install_hosts.ps1`、`start.ps1`、`status.ps1`、`switch_mode.ps1`、`selftest.py`
都读这一个文件，保证 hosts 写的 IP 和桩实际绑定的 IP 永远一致。

> **注意监听地址与 hosts 目标地址不是一回事**：`0.0.0.0` 是**监听**地址
> （桩监听全部本地地址），但 hosts 里不能写 `0.0.0.0` —— 那不是合法的目标 IP。
> `install_hosts.ps1` 会自动把 `0.0.0.0` 换算成 `127.0.0.1` 再写 hosts
> （见 `_b/tools/hosts_common.ps1` 的 `ConvertTo-MhwHostsTarget`）。

**默认绑 `0.0.0.0` 而不是 `127.0.0.1`**：游戏实际连的是 `127.1.33.7` 这类
非标准回环地址，只绑 `127.0.0.1` 收不到游戏流量（见下方「实现细节 ⓪」）。

**如果 443 端口被别的程序占了**（常见：`steamcommunity_302`、加速器、
本地代理），有两种处理：

| 做法 | 操作 | 适用 |
|---|---|---|
| 让出端口 | 退出占用程序，保持 `0.0.0.0 443` | 推荐，最干净 |
| 换具体回环地址 | `bind.conf` 改成 `127.0.0.2 443`，重跑 [1] 一键安装 | 占用程序不方便停 |

第二种可行是因为 Windows 整个 `127.0.0.0/8` 都是回环地址：桩绑
`127.0.0.2:443`，与绑在 `127.0.0.1:443` 的程序各占各的，互不冲突。
**改完必须重跑一次 `install_hosts.ps1`**，否则 hosts 还指向旧 IP。

> 如果只想覆盖 `127.0.0.1` 一个地址（确认没有加速器改道），
> 把 `bind.conf` 改成 `127.0.0.1 443` 更安全。

**域名清单**也不再散落在各脚本里，统一在 `_b/stub/hosts_domains.txt`（15 条），
由 `Get-MhwHostsDomains` 读取。`install_hosts.ps1`、`hosts_guard.ps1`、
`status.ps1` 共用，避免三处走样。

查看当前谁占着 443：

```powershell
Get-NetTCPConnection -LocalPort 443 -State Listen | Select-Object LocalAddress,OwningProcess
```

### 3. 启动桩

```powershell
powershell -ExecutionPolicy Bypass -File "_b\run_server.ps1"
```

或用带进程保护的模式切换：

```powershell
powershell -ExecutionPolicy Bypass -File "_b\tools\switch_mode.ps1" offline
powershell -ExecutionPolicy Bypass -File "_b\tools\switch_mode.ps1" online
powershell -ExecutionPolicy Bypass -File "_b\tools\switch_mode.ps1" status
```

`switch_mode.ps1` 在游戏运行时拒绝切换——切换会掐断连接池，客户端报 `S9052`。

### 4. 自测

```powershell
python _b\selftest.py
```

默认连 `bind.conf` 里的地址；也可显式指定 `--host 127.0.0.2 --port 443`。
期望 4/4 域名 `CN` 匹配、证书链校验通过、msgpack 往返正常。

> 只测 4 个代表域名（hjm / mtm / playfab / obt-api），不是全部 15 个。
> 从菜单 [2] 启动时 `start.ps1` 会自动带上 `--host`，无需手动指定。

---

## 目录

```
_b/
├─ certs/make_certs.py      CA + 逐域名证书（增量签发，不重建 CA）
├─ stub/stub_server.py      TLS 桩：HTTP 路由 / WebSocket / 录制
├─ stub/bind.conf           绑定地址（IP PORT），所有脚本共用
├─ stub/hosts_domains.txt   hosts 重定向域名清单（唯一来源）
├─ stub/ws_frame.py         最小 WS 帧解析（分片 / 掩码 / deflate）
├─ stub/routes.json         脱敏后的回放表
├─ tools/install_hosts.ps1  hosts 重定向（带备份）
├─ tools/hosts_common.ps1   hosts 目标 IP 换算 + 域名清单读取（共享）
├─ tools/hosts_guard.ps1    hosts 守护
├─ tools/install_ca.ps1     根证书安装
├─ tools/switch_mode.ps1    在线 / 离线模式切换（带进程保护）
├─ tools/refresh_tokens.py  刷新 routes 里 JWT 的 exp
├─ selftest.py              证书链 + SNI + msgpack 自测
└─ steam_emu/               Steam 模拟层（steamclient 注入模式为主，regular 替换为备选）
```

---

## 六个必须知道的实现细节

**⓪ 证书 SAN 必须含 IP，且桩要绑 `0.0.0.0`**（2026-12-15 新增，曾长期误判为「证书 pinning」）

客户端实际连的是 **`127.1.33.7`**（不是 `127.0.0.1`），而且**不带 SNI**。
无 SNI 的连接会落到桩的 default 证书上，如果那张证书的 SAN 里没有对应 IP，
客户端按 IP 校验失败后会**静默关闭连接、连一个 HTTP 请求都不发** ——
日志上看起来就像「握手成功但被 pinning 拒绝」。

因此：

- `_b/certs/leaf/_default.crt` 的 SAN 必须包含 `127.1.33.7`、`127.0.0.1` 等回环 IP
- `stub_server.py` 的 `make_context()` 把无 SNI 连接交给 `_default`，而不是 `DOMAINS[0]`
- 桩必须绑 `0.0.0.0:443`，绑 `127.0.0.1` 收不到游戏流量

> `make_certs.py` 现在会同 `_default` 一起签发（SAN 含全部域名 + 回环 IP），
> 并且会校验已有证书的有效期与 SAN：过期或"还没生效"（系统时钟被改过会出现）会自动重签。

**⓪′ 路由回退要避开通配 `*`**

客户端不带 SNI 时 `Host` 头就是 IP，按 host 查不到路由，需要跨 host 按路径回退。
但 `hjm` 有一条 `*` 通配规则返回空 `{}`，回退时它会抢先命中，
导致**所有请求都返回 2 字节 `{}`**（日志仍显示 `HIT`，极难发现）。

`find_route()` 的正确顺序：①按 host 精确查 → ②跨 host **只认精确路径且须唯一命中** → ③最后才回落通配。

**① S3 预签名上传要吃掉**
`hunter/profile/update` 返回的是 AWS 预签名 URL（10 分钟有效），客户端拿它 PUT 存档。
把 S3 域名接进桩、PUT 一律回 200，否则客户端卡在这里不发 `/auth/ticket`，后续 WS 全部不会建立。

**② WebSocket 子协议必须回显**
客户端握手带 `Sec-WebSocket-Protocol: access_token, <Ticket>`。
服务器不回 `access_token` 的话，客户端 **62 毫秒就断开**，房间创建报 `EA_19e1a`。

**③ CDN banner 要清空**
`delivery_data/get` 里的 `TitleBannerInfo[].DownloadUrl` 是签名 URL，过期后 403 会被客户端当成致命错误（`ES_403`）。
把 `TitleBannerInfo` 置空即可，UI 只是少个横幅。

**④ 桩已支持 HTTP/2**
真实 Capcom 服务器在客户端同时提供 `h2` 与 `http/1.1` 时**优先选 h2**（实测）。
桩的服务端 ALPN 现为 `["h2", "http/1.1"]`，并用 `h2` 库实现了 HTTP/2 服务端
（`handle_h2()` / `_h2_respond()`），**复用同一套 `routes.json` 回放逻辑**。
遇到 `PRI * HTTP/2.0` preface 会真正接管连接，不再回 505。

**⑤ UI 显示为空不代表流程卡死**
`/v1/consent/countries/zh-hans` 的列表、用户协议正文即使显示为空，游戏往往仍能继续往下走。
**国家列表空白时直接点中间按钮即可通过；协议页三个按钮中点左边会闪退、点右边弹同意框、点中间直接进入。**
先试能不能点过去，再纠结显示问题。完整操作要点见 [从头重置存档并完整测试](#从头重置存档并完整测试)。

> `countries` 的正确响应形态是**对象包数组**：`{"language":"zh-hans","countries":[{"country_code":"CN","country_name":"中国"}]}`。
> 直接返回纯数组 `[{...}]` 会让客户端**不再请求后续接口**，直接退回「无法连接至网络」。

---

## 从头重置存档并完整测试

想验证「全新玩家」路径，或者准备从零录一遍完整流程时，按下面做。
这条流程已实测走通：清空本地存档 → 启动 → 走完首次设置 → 建角色 → 进大厅 → 接任务 → 保存，全程无报错。

### 1. 本地存档在哪里

游戏**不写自己的目录**，存档由 Steam 模拟层托管在：

```
%APPDATA%\GSE Saves\<AppId>\remote\win64_save\
```

MHWilds Ascendance OBT 的 AppId 是 `3065170`，所以完整路径是：

```
%APPDATA%\GSE Saves\3065170\remote\win64_save\
```

里面通常是 4 个文件：

| 文件 | 大小 | 说明 |
|---|---|---|
| `SS4_data00-1.bin` | 约 97 KB | 主存档 |
| `SS4_data002Slot.bin` | 约 193 KB | 第 2 槽位 |
| `SS4_data003Slot.bin` | 约 193 KB | 第 3 槽位 |
| `SS4_data004Slot.bin` | 约 193 KB | 第 4 槽位 |

> AppId 也可以从游戏目录的 `steam_appid.txt` 读到，不必死记。

### 2. 备份（先做这一步）

```powershell
$src = "$env:APPDATA\GSE Saves\3065170"
$dst = "$env:USERPROFILE\Desktop\MHWilds-save-backup-$(Get-Date -Format 'yyyyMMdd-HHmmss')"

New-Item -ItemType Directory -Force -Path $dst | Out-Null
Copy-Item -Path "$src\*" -Destination $dst -Recurse -Force

# 核对文件数与总字节数，两边必须一致
Get-ChildItem $src -Recurse -File | Measure-Object Length -Sum
Get-ChildItem $dst -Recurse -File | Measure-Object Length -Sum
```

**务必先备份再清空**。存档一旦被新进度覆盖就无法找回。

### 3. 清空存档

```powershell
$saves = "$env:APPDATA\GSE Saves\3065170\remote\win64_save"
Get-ChildItem $saves -File -Force | Remove-Item -Force
```

**只删 `win64_save` 里的文件，保留目录本身** —— 目录结构留着，模拟层会自己往里写新档。

### 4. 重启桩与游戏

存档是客户端本地的，**服务器侧不存任何存档**（S3 通配路由对所有 PUT/GET 都回空 200），
所以清空本地就等于真正从头开始，不用清 `routes.json`、也不用重装证书。

不过仍建议**重启一次桩**，让日志从干净状态开始，方便对照：

```powershell
# 停掉旧桩
Get-NetTCPConnection -LocalPort 443 -State Listen |
  Where-Object { $_.LocalAddress -eq '0.0.0.0' } |
  ForEach-Object { Stop-Process -Id $_.OwningProcess -Force }

# 归档旧日志，便于之后 diff
$log = "_b\logs\stub_$(Get-Date -Format 'yyyyMMdd').log"
if (Test-Path $log) { Move-Item $log "$log.bak_$(Get-Date -Format 'HHmmss')" -Force }

# 重新起桩（必须 0.0.0.0，不能只绑 127.0.0.1）
Start-Process python -ArgumentList '"_b\stub\stub_server.py"','--host','0.0.0.0','--port','443' -WindowStyle Hidden
Start-Sleep 5
Get-NetTCPConnection -LocalPort 443 -State Listen   # 应看到 0.0.0.0:443

# 起游戏（steamclient 模式，不要替换 DLL）
$d = "_b\steam_emu\steamclient_mode"
Start-Process "$d\steamclient_loader_x64.exe" -WorkingDirectory $d
```

### 5. 首次流程的操作要点（**两个坑，必看**）

清空存档后走的是全新玩家路径：`选语言 → 选国家 → 用户协议 → 创建角色 → 登录 → 大厅`。
其中有两处 UI 会误导人：

| 环节 | 现象 | 正确操作 |
|---|---|---|
| **选国家 / 地区** | 列表**显示为空** | ⚠️ **直接点中间按钮即可通过**，不必等列表加载出来 |
| **用户协议** | 三个按钮，界面可能空白 | ⚠️ **只点中间那个**（见下） |

用户协议页三个按钮的实测结果：

| 位置 | 结果 |
|---|---|
| **左边** | ❌ **闪退** |
| 右边 | 弹出「同意分析协议」确认框 |
| **中间** | ✅ **直接进入** |

> 这两点是最容易卡住新手的地方。**列表为空不代表流程卡死**，能点过去就继续往下走。

### 6. 判断是否真的从零开始

看桩日志（`_b\logs\stub_<日期>.log`）。全新流程会先走一串**只有首次启动才会请求**的接口：

```
GET  /v1/consent/countries/zh-hans                    278 B
GET  /v1/consent/restrictions/                         60 B
GET  /v1/consent/documents/EAR-BX-WW/zh-hans/over     267 B
GET  /consents/EAR-BX-WW/analysis/1/zh-hans.json      372 B
POST /auth/login                                      291 B
```

画面会停在 **「调整画面亮度 2/3 — 最高亮度」** —— 这是全新存档才有的初次启动设置流程。
如果你直接进了大厅并看到存档选择，说明清空没生效（检查是不是删错了目录，或游戏没完全退出就删）。

日志里每行 `HIT` 都应有对应字节数，`STATS` 行应为 `未命中 0 | 错误 0`。

### 7. 恢复备份

```powershell
$backup = "$env:USERPROFILE\Desktop\MHWilds-save-backup-<时间戳>"
$saves  = "$env:APPDATA\GSE Saves\3065170\remote\win64_save"

Get-ChildItem $saves -File -Force | Remove-Item -Force      # 先清掉新档
Copy-Item -Path "$backup\*" -Destination $saves -Recurse -Force
```

游戏运行中不要覆盖存档，先退出游戏再恢复。

---

## 脱离 Steam 启动

官方关服后 Steam 可能不再允许启动该 App。`_b/steam_emu/` 提供 Steam 模拟层，
但**有两种截然不同的实现方式，本项目只用其中一种** —— 这点很重要，选错会崩。

| 模式 | 做法 | 本项目状态 |
|---|---|---|
| **`steamclient` 模式** | 保留游戏**原版** `steam_api64.dll` 不动，由 `steamclient_loader_x64.exe` 注入 `steamclient64.dll` | ✅ **推荐，实测走通的唯一路径** |
| `regular` 模式 | 用 Goldberg 的 `steam_api64.dll` **替换**游戏原版 DLL | ❌ **MHWilds 上会崩 `0xC0000005`，不要用** |

> **这是本项目最容易踩的坑**：网上大多数 Goldberg 教程讲的是 `regular` 模式（替换 DLL），
> 但 MHWilds 不能这么做。正确做法是 `steamclient` 模式，游戏目录里的
> `steam_api64.dll` 必须保持**原版 298,384 字节**不变。

### 快速开始（steamclient 模式）

**1. 准备 `steamclient_mode/` 目录**

本仓库**不分发**这些二进制（版权原因）。从
[gse_fork releases](https://github.com/alex47exe/gse_fork/releases) 下载
**experimental steamclient 构建**，解压后把下列文件放进 `_b\steam_emu\steamclient_mode\`：

```
_b\steam_emu\steamclient_mode\
├─ steamclient.dll
├─ steamclient64.dll
├─ ColdClientLoader.ini
├─ steamclient_loader_x32.exe
├─ steamclient_loader_x64.exe
├─ GameOverlayRenderer.dll        （建议一并放入，部分程序会检测它是否存在）
├─ GameOverlayRenderer64.dll      （建议一并放入）
├─ extra_dlls\                    （可选：内存补丁 DLL）
└─ userdata\
```

> 该目录下自带的 `README.experimental_steamclient.md` 是原作者说明，可对照检查。

**2. 确认 `ColdClientLoader.ini` 指向你的游戏**

```ini
[SteamClient]
Exe=E:\SteamLibrary\steamapps\common\MonsterHunterWildsBetatest\MonsterHunterWilds.exe
ExeRunDir=E:\SteamLibrary\steamapps\common\MonsterHunterWildsBetatest
AppId=3065170
SteamClientDll=steamclient.dll
SteamClient64Dll=steamclient64.dll
```

`Exe` / `ExeRunDir` 必须是**你自己的**游戏路径，`AppId` 必须是 `3065170`。

**3. 启动**

菜单 `[5] Steam 伪装` → 选 `[1]` 检查 → 选 `[2]` 启动。

或直接命令行（**工作目录必须是 loader 所在目录**，它按相对路径找 dll 和 ini）：

```powershell
$d = "_b\steam_emu\steamclient_mode"
Start-Process "$d\steamclient_loader_x64.exe" -WorkingDirectory $d
```

**4. 确认没有误用 regular 模式**

```powershell
# 游戏目录里这两个文件应该都是 298,384 字节（原版大小）
Get-ChildItem "E:\SteamLibrary\steamapps\common\MonsterHunterWildsBetatest" -Filter "steam_api64*" |
  Select-Object Name, Length
```

如果 `steam_api64.dll` 大小不是 298,384，说明被 regular 模式替换过，
用菜单 `[5]` → `[3]` 恢复原版 DLL。

### 关于 `regular` 模式（备选，不建议）

`install_emu.ps1` / `uninstall_emu.ps1` 保留的是 regular 模式（替换 DLL）的实现，
**仅供其它游戏参考**。在 MHWilds 上实测会崩 `0xC0000005`，原因是该游戏的 Steam 接口调用
在 DLL 被替换后行为不一致。

菜单里保留它但加了警告，安装前需要输入 `yes` 二次确认。用之前请务必确认：

- 游戏目录里已有 `steam_api64.dll.orig` 备份（卸载时靠它恢复）
- 你清楚自己不是在 MHWilds 上用

> 两种模式的配置文件位置也不同：`steamclient` 模式的配置放在
> `steamclient64.dll` 旁边；`regular` 模式的配置是游戏目录下的 `steam_settings/`。
> 两者**不要混用**。

---

## 回滚

```powershell
powershell -ExecutionPolicy Bypass -File "_b\tools\uninstall_hosts.ps1"
powershell -ExecutionPolicy Bypass -File "_b\tools\uninstall_ca.ps1"
Get-NetTCPConnection -LocalPort 443 -State Listen | ForEach-Object { Stop-Process -Id $_.OwningProcess -Force }
```

---

## 手柄支持

### 一句话

**Xbox 手柄（XInput）即插即用；PS5、Switch / NS2 手柄需要先用软件转成 XInput。**

### 为什么会这样

游戏本身通过 Steam Input 读手柄，而 Steam Input 的数据由模拟层提供。
模拟层 Windows 端的手柄后端是 [libgamepad](https://github.com/mtwilliams/libgamepad)，
**它的 Windows 实现只调用 `XInputGetState`**：

```c
#if defined(_WIN32)
#   include "xinput.h"
#   pragma comment(lib, "XINPUT9_1_0.lib")

static void GamepadUpdateDevice(GAMEPAD_DEVICE gamepad) {
    XINPUT_STATE xs;
    if (XInputGetState(gamepad, &xs) == 0) {   // 唯一的数据来源
        ...
    }
}
```

对比两个平台的实现规模：

| 平台 | 代码量 | 后端能力 |
|---|---|---|
| Windows | 约 1.4 KB | 仅 XInput |
| Linux | 约 16 KB | evdev / ioctl / EVIOC / hidraw 完整 HID |

Windows 端**没有任何 HID 枚举代码**，所以它看不见走 HID 接口的 DualSense、
Switch Pro 等手柄——即使系统已经识别到设备。

> **限制不在游戏侧**。游戏自带的 `actionManifest` 声明了六种手柄类型
> （`controller_xboxone` / `xboxelite` / `xbox360` / `ps5` / `ps4` / `switch_pro` / `neptune`），
> 也就是说只要手柄数据能进到 XInput 槽位，游戏就能正确识别并切换键位提示。

### 各手柄对照

| 手柄 | 直连可用 | 需要中转 | 推荐工具 |
|---|---|---|---|
| Xbox One / Series | ✅ | — | — |
| Xbox 360 | ✅ | — | — |
| Xbox Elite | ✅ | — | — |
| PS5 DualSense | ❌ | ✅ | [DualSenseX](https://github.com/Paliverse/DualSenseX) 或 [DS4Windows](https://github.com/Ryochan7/DS4Windows) |
| PS4 DualShock 4 | ❌ | ✅ | DS4Windows |
| Switch Pro / NS2 Pro | ❌ | ✅ | [BetterJoy](https://github.com/Davidobot/BetterJoy) 或 DS4Windows |
| Steam Deck（外接） | ❌ | ✅ | 视串流方式而定 |

### 解决办法：用 ViGEm 把非 Xbox 手柄转成 XInput

原理是一条链：

```
真实手柄 (HID)  →  中转工具  →  ViGEm 虚拟 Xbox 手柄  →  模拟层 XInputGetState 读到
```

**步骤：**

1. 安装 [ViGEm Bus 驱动](https://github.com/nefarius/ViGEmBus/releases)（装完需重启）
2. 按上表选一个中转工具并安装
3. 工具里确认手柄已被识别，并启用「模拟 Xbox 360 手柄」
4. 正常走菜单 `[2]` 起桩 → `[5]` → `[2]` 启动游戏

**验证是否生效**（PowerShell 直接问 XInput 槽位）：

```powershell
Add-Type -TypeDefinition @'
using System;using System.Runtime.InteropServices;
public class XP{
 [StructLayout(LayoutKind.Sequential)] public struct G{public ushort b;public byte lt;public byte rt;public short lx;public short ly;public short rx;public short ry;}
 [StructLayout(LayoutKind.Sequential)] public struct S{public uint p;public G g;}
 [DllImport("xinput1_4.dll")] public static extern int XInputGetState(int i, ref S s);
 public static string Scan(){var sb=new System.Text.StringBuilder();
  for(int i=0;i<4;i++){var s=new S();int rc=XInputGetState(i,ref s);
   sb.Append("slot"+i+" rc="+rc+(rc==0?" 已连接":" 空")+"\n");}return sb.ToString();}}
'@
[XP]::Scan()
```

`rc=0` 表示该槽位有手柄；`rc=1167`（`ERROR_DEVICE_NOT_CONNECTED`）表示空。
**只要有一个槽位是 `rc=0`，模拟层就能读到。**

### 中转的代价

中转不是无损的，需要知道：

| 项 | 影响 |
|---|---|
| 键位图标 | 显示 Xbox 的 A/B/X/Y，不是 △○✕□ |
| 触摸板 | 不可用 |
| 陀螺仪 | 不可用 |
| HD 震动 / 自适应扳机 | 丢失，只剩普通震动 |

想要原生 PS5 支持（正确图标 + 自适应扳机）需要给模拟层的 `gamepad.c`
增加 HID 后端，属于上游 [gse_fork](https://github.com/alex47exe/gse_fork) 的改动范围。

### 如果 Xbox 手柄也没反应

按顺序检查：

1. **确认 XInput 能看见它** —— 跑上面那段 PowerShell，看有没有 `rc=0`
2. **确认配置文件在位** —— `_b\steam_emu\steamclient_mode\steam_settings\` 下应有
   `controller\controls.txt`（18 条动作）和含 `steam_input=1` 的 `configs.app.ini`
   （菜单 `[5]` 会自动补，状态栏会显示「手柄: 已启用」）
3. **确认 CA 一致** —— 菜单 `[4]` 看「CA 一致性」，不一致会 R1152，进不了游戏

> 配置目录是 **`steamclient64.dll` 所在目录**，不是游戏目录。
> 模拟层用 `get_full_program_path()` 定位配置，loader 不设 `GseAppPath` 时
> 回退到 DLL 自身所在目录。放游戏目录完全无效。

### 地图键和菜单键是反的？（旧版必看）

**v1.0.9 及更早的版本有这个问题**：按 View（左小键）出的是菜单，按 Menu（右小键）出的是地图。
v1.0.10 起已修正。

原因是 `controller\controls.txt` 里两个动作名写反了。游戏自带的
`actionManifest\config_controller_xboxone.vdf` 里，`group 0`（`mode = switches`）的实际绑定是：

| vdf 里的输入 | Xbox 实体键 | 绑定的动作 |
|---|---|---|
| `button_escape` | View / Back（左） | `CRight` |
| `button_menu` | Menu / Start（右） | `CLeft` |

所以正确写法是：

```
CLeft=BACK      # 菜单
CRight=START    # 地图
```

**已经装过旧版的话，脚本不会自动覆盖**（`controls.txt` 存在时直接跳过），必须手动改
`_b\steam_emu\steamclient_mode\steam_settings\controller\controls.txt` 这两行，
然后重启游戏。

> 另外，`CLeft`/`CRight` 的命名来自 PlayStation 手柄的 Create / Options 键，
> 与 Xbox 的 View / Menu 是同一个物理位置的对应关系 —— 这也是当初容易写反的原因。

---

## 已知边界

| 项 | 状态 |
|---|---|
| HTTP 接口 | 已回放，覆盖登录 → 大厅 → 建房间 → 任务 → 结算 |
| WebSocket | 本地桩握手 + 心跳；业务帧只记录不回放（客户端不等响应） |
| 房间协议 | 43 字节自定义二进制，仅在 WS 上做状态上报，未解析语义 |
| 证书 pinning | 未遇到；若客户端校验内置 CA，需要额外 hook |
| 手柄（XInput） | 支持。Xbox 手柄即插即用，见上文「手柄支持」 |
| 手柄（PS5 / NS2） | **不支持直连**，需 ViGEm 转成 XInput，见上文「手柄支持」 |
| 手柄键位 | 18 条动作已对齐游戏 vdf。v1.0.9 及更早地图键/菜单键相反，见「地图键和菜单键是反的？」 |
| 私人大厅 | 创建私人大厅仍会失败；单人在线不受影响 |

---

## 致谢

- [**OranImp/mhwilds-offline-lab**](https://github.com/OranImp/mhwilds-offline-lab) — **本项目的上游**
  最初的桩框架、路由录制思路与协议分析起点均来自这里。上游已停止维护，本项目在其基础上继续开发
- [REFramework](https://github.com/praydog/REFramework) — 运行时脚本与内存访问
- [Goldberg Steam Emulator](https://github.com/alex47exe/gse_fork) — Steam API 模拟
  （本项目用其 **steamclient 注入模式**，不替换游戏原版 `steam_api64.dll`）
- 协议结构来自对客户端二进制与 OBT 期间流量的分析

---

## 许可证

本项目采用 **MIT License**，见 [LICENSE](LICENSE)。

它**源自** [OranImp/mhwilds-offline-lab](https://github.com/OranImp/mhwilds-offline-lab)
（作者：OranImp），上游同样以 MIT 发布。

> **关于来源与 fork 关系**
>
> 本项目最初以 GitHub fork 形式创建，**已于 2026-12-17 脱离 fork 网络**（Leave fork network），
> 成为独立仓库 —— 原因是上游作者明确表示原仓库不再维护。因此 GitHub 页面**不再显示**
> 「Forked from …」标记，**来源信息只在本 README 与 `LICENSE` 中保留**。
>
> 脱离 fork 只影响 GitHub 上的派生关系，**不改变任何许可义务**：MIT 要求保留的版权声明
> `Copyright (c) 2026 OranImp` 仍在 `LICENSE` 中，上游链接仍在本文档中。
>
> 上游的历史贡献（最初的桩框架、路由录制思路、协议分析起点）是本项目得以存在的前提，
> 在此一并致谢。

> **注意：MIT 只覆盖本仓库里的代码与文档。**
> 下列内容**不随本仓库分发**，其权利归各自所有者，使用前请自行确认：
>
> - `steamclient64.dll` / `steam_api64.dll` 等 Steam 客户端二进制（Valve 专有）
> - Goldberg / gse_fork 模拟层二进制（上游分发条款以其仓库为准）
> - 《怪物猎人：荒野》的游戏数据、`actionManifest` 与存档
>
> 仓库的 `.gitignore` 已排除私钥、抓包、日志与模拟层二进制，避免误提交。

