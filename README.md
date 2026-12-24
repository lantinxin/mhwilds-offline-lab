# MHWilds Ascendance OBT — 本地服务复现（game preservation）

《Monster Hunter Wilds: Ascendance》公开测试结束后，客户端因拿不到官方服务器响应而无法进入游戏。
本项目用**本地 TLS 服务桩**复现 OBT 期间的接口行为，让存档与内容在官方关服后仍可访问。

> 面向存档保存与协议研究。不包含游戏本体、不绕过 DRM、不分发任何 Capcom 资源。

**来源**：本项目源自 [OranImp/mhwilds-offline-lab](https://github.com/OranImp/mhwilds-offline-lab)（MIT）。
因上游作者精力有限，本仓库在其基础上继续修复与扩展。二次分发请同时注明上游来源，详见[许可证](#许可证)。

---

## 当前状态

**单人在线模式完整可用**，实测走通全流程无报错：

```
启动 → 选语言 → 选国家 → 用户协议 → 创建角色 → 登录 → 进大厅
     → 加载存档 → 进入游戏 → 接任务 → 进入任务场景 → 任务返回 → 保存
```

| 功能 | 状态 |
|---|---|
| 单人在线（含任务、保存） | ✅ **完整可用** |
| 语言 | ✅ 简繁中文、英日法德等 14 种 |
| 手柄 | ✅ Xbox 直连；PS5 / Switch 需中转 |
| 创建私人大厅 | ⚠️ 卡在「正在连接中」 |
| 多人大厅 / 联机 | ❌ 专用服务器架构，非 P2P，无数据基础 |

> `routes.json` 共 **60 条**（57 条精确路径 + 3 条通配），其中主域名
> `api.obt.wilds.monsterhunter.com` 下 45 条，覆盖登录 → 大厅 → 任务 → 结算全流程。

---

## 环境要求

- Windows 10 / 11 x64
- Python 3.11+（安装时勾选 Add to PATH）
- 首次运行自动 `pip install msgpack h2 cryptography`
- 磁盘预留 **60 GB 以上**（游戏本体约 52 GB）

---

## 快速开始

前提：游戏本体已就位。还没下载？先看 [获取游戏本体](docs/获取游戏本体.md)。

### 第 0 步：放好 Steam 模拟层文件（只需做一次）

本仓库**不分发**这些二进制（版权原因），需要从 [gse_fork releases](https://github.com/alex47exe/gse_fork/releases)
下载附件 `emu-win-release.7z`。**整个目录拷过去最省事，不用挑文件**：

```powershell
# 1) 把 emu-win-release.7z 解压到任意位置，进入解压出来的 release 目录
# 2) 把 steamclient_experimental 里的所有内容复制进本工具的 steamclient_mode
Copy-Item "release\steamclient_experimental\*" "_b\steam_emu\steamclient_mode\" -Recurse -Force
```

拷完是这些文件（7 个二进制 + `extra_dlls`）：

```
steamclient.dll   steamclient64.dll   steamclient_loader_x64.exe   steamclient_loader_x32.exe
GameOverlayRenderer.dll   GameOverlayRenderer64.dll
extra_dlls\steamclient_extra_x32.dll   extra_dlls\steamclient_extra_x64.dll
```

> **拷完后必须做一步**：压缩包自带的 `ColdClientLoader.ini` 是 Goldberg 原版模板，
> `Exe` 指向 `steamapps\common\game_folder\game.exe`、`AppId` 是空的。
> 所以接着要走下面第 4 步（菜单 `[5]` → `[5]` 同步游戏目录）把它覆盖成本机路径，否则启动会找不到游戏。

> **必须是 `steamclient` 模式，不能换成 regular 模式替换 DLL** —— MHWilds 上会崩 `0xC0000005`。
> 游戏目录里的 `steam_api64.dll` 要始终保持原版 298,384 字节。
> 完整说明见 [Steam 模拟层](docs/Steam模拟层.md)。

### 第 1～5 步：双击 `Start.cmd` 跟着菜单走

| 步骤 | 选什么 | 做什么 |
|---|---|---|
| 1 | `[1]` 一键安装 | 生成证书 → 装 CA（用户级，不弹 UAC）→ 写 hosts（弹一次 UAC） |
| 2 | `[2]` 起桩 | **只**启动 443 上的本地服务桩，**不会启动游戏** |
| 3 | `[5]` → `[1]` | 进 Steam 伪装子菜单，**校验** steamclient 模式是否就绪 |
| 4 | `[5]` → `[5]` | **同步游戏目录**：按当前游戏路径重新生成 `ColdClientLoader.ini` |
| 5 | `[5]` → `[2]` | 用 **steamclient 模式**注入启动游戏 |

> `[5]` 是子菜单，`[1]`/`[5]`/`[2]` 都是**在子菜单里**选的，子菜单里操作完选 `[0]` 才回主菜单。

### 装好之后：双击 `启动游戏.cmd` 一键启动

上面五步做完一次之后，每次玩不必再走菜单 —— 直接双击根目录的 `启动游戏.cmd`
（英文系统用 `Launch Game.cmd`）：

| 它自动做的事 | 说明 |
|---|---|
| 检查安装状态 | 根证书 / hosts / Python / 模拟层文件，缺哪项就停下并说明怎么补 |
| 起桩 | 桩没在运行才起，已在运行则跳过 |
| 启动游戏 | 按当前游戏目录校正 `ColdClientLoader.ini`，再用 steamclient 模式注入启动 |

> **它只对「已经装好」的机器有效。** 从没跑过 `[1]` 一键安装的话，它只会打印
> 「还没有完成安装」并告诉你怎么办，**不会启动游戏，也不改任何系统设置**。

**为什么不能直接双击 `MonsterHunterWilds.exe`**：游戏用的是原版 `steam_api64.dll`，
直接跑会走真实 Steam 认证，而 OBT 的 AppId `3065170` 已关服 —— 会在极早期崩溃，
桩连一个请求都收不到。必须由 loader 注入 `steamclient64.dll` 绕过认证。

---

## 文档索引

README 只做入口，细节都在 `docs/`：

| 文档 | 什么时候看 |
|---|---|
| [获取游戏本体](docs/获取游戏本体.md) | 还没下载游戏、路径填不对、想核对文件是否完整 |
| [安装与启动](docs/安装与启动.md) | 命令行安装、菜单各项详解、443 端口冲突、卸载还原（回滚） |
| [排错](docs/排错.md) | **遇到报错先查这里** —— 按错误码 / 现象索引（R1118、R1152、ES_403、EA_19e1a、CSE-00200-0-0、9009…） |
| [存档管理](docs/存档管理.md) | 备份、迁移在线期存档、从零重置 |
| [Steam 模拟层](docs/Steam模拟层.md) | 模拟层文件放哪、两种模式的区别 |
| [技术细节](docs/技术细节.md) | 工作原理、路由与证书链路、已知边界 |
| `使用说明.txt` | 纯文本版操作说明，给不看 Markdown 的人 |

---

## 常见问题

完整清单见 [排错](docs/排错.md)，这里只列最常见的五个。

### 一键安装四个源全报「退出码 9009」

`python` 命中的是 Microsoft Store 的 0 字节占位符，不是真正的 Python。
v1.0.14 起脚本会自动绕过；仍失败就重装 Python 并勾选 **Add python.exe to PATH**。
详见 [排错 · 依赖装不上](docs/排错.md#依赖装不上退出码-9009)。

### 桩起不来 / 443 端口被占用

hosts 改不了端口，桩必须占 443。先退出占用程序（`steamcommunity_302`、加速器、本地代理）；
停不掉就把 `_b/stub/bind.conf` 改成 `127.0.0.2 443` 并重跑 `[1]`。
详见 [安装与启动 · 关于 443 端口](docs/安装与启动.md#关于-443-端口)。

### 国家列表 / 协议页显示空白

**列表为空不代表流程卡死。** 选国家直接点中间按钮通过；用户协议页三个按钮**只点中间那个**
（左边会闪退）。详见 [排错 · 国家列表 / 协议页显示空白](docs/排错.md#国家列表--协议页显示空白)。

### 手柄没反应

Xbox 手柄即插即用；PS5 / Switch 手柄要走 ViGEm 转成 XInput。
详见 [排错 · 手柄没反应](docs/排错.md#手柄没反应)。

### 想恢复官方联网 / 玩正式版

桩和 hosts 生效期间，本机《荒野》会卡在「正在连接服务器」，这是预期行为。
用菜单 `[7]` 卸载一次还原（停桩 + 移除 hosts + 卸根证书）。
详见 [安装与启动 · 手动重置与卸载](docs/安装与启动.md#手动重置与卸载)。

---

## 致谢

- [**OranImp/mhwilds-offline-lab**](https://github.com/OranImp/mhwilds-offline-lab) — **本项目的上游**。
  最初的桩框架、路由录制思路与协议分析起点均来自这里
- [REFramework](https://github.com/praydog/REFramework-nightly/releases/latest) — 运行时脚本与内存访问
- [Goldberg Steam Emulator](https://github.com/alex47exe/gse_fork) — Steam API 模拟（用其 steamclient 注入模式）
- [kvasszn/ree-save-editor](https://github.com/kvasszn/ree-save-editor) — RE Engine DSSS / Mandarin 存档格式参考
- [OranImp/Wilds-Beta-Transfer](https://github.com/OranImp/Wilds-Beta-Transfer) — 本体存档转换工具（**GNU GPL-3.0**）。
  这是**独立项目**，本仓库不含其任何代码，仅推荐给想迁移正式版存档的用户
- 协议结构来自对客户端二进制与 OBT 期间流量的分析

---

## 许可证

本项目采用 **MIT License**，见 [LICENSE](LICENSE)。

它**源自** [OranImp/mhwilds-offline-lab](https://github.com/OranImp/mhwilds-offline-lab)（作者：OranImp），
上游同样以 MIT 发布。原始版权声明 `Copyright (c) 2026 OranImp` 已在 `LICENSE` 中完整保留。

**关于 fork 关系**：本项目最初以 GitHub fork 形式创建，**已于 2026-12-17 脱离 fork 网络**
（上游作者精力有限，本项目后续的修复与扩展在此独立进行）。因此 GitHub 页面不再显示「Forked from …」标记，
**来源信息只在本 README 与 `LICENSE` 中保留**。脱离 fork 只影响派生关系，**不改变任何许可义务**。

如果你要引用或二次分发本项目，请同时注明上游来源：

```
基于 OranImp/mhwilds-offline-lab (MIT) 修改
https://github.com/OranImp/mhwilds-offline-lab
```

> **注意：MIT 只覆盖本仓库里的代码与文档。** 下列内容**不随本仓库分发**，
> 其权利归各自所有者：`steamclient64.dll` / `steam_api64.dll` 等 Steam 客户端二进制（Valve 专有）、
> Goldberg / gse_fork 模拟层二进制、《怪物猎人：荒野》的游戏数据与存档。
> 仓库的 `.gitignore` 已排除私钥、抓包、日志与模拟层二进制，避免误提交。
