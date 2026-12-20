# MHWilds Ascendance OBT — 本地服务复现（game preservation）

《Monster Hunter Wilds: Ascendance》公开测试结束后，客户端因拿不到官方服务器响应而无法进入游戏。
本项目用**本地 TLS 服务桩**复现 OBT 期间的接口行为，让存档与内容在官方关服后仍可访问。

> 面向存档保存与协议研究。不包含游戏本体、不绕过 DRM、不分发任何 Capcom 资源。

**来源**：本项目源自 [OranImp/mhwilds-offline-lab](https://github.com/OranImp/mhwilds-offline-lab)（MIT）。
因上游作者精力有限，本仓库在其基础上继续修复与扩展。二次分发请同时注明上游来源，详见[许可证](#许可证)。

---

## 目录

- [它解决什么问题](#它解决什么问题)
- [当前状态](#当前状态)
- [获取游戏本体](#获取游戏本体)
- [快速开始](#快速开始)
- [菜单说明](#菜单说明)
- [常见问题](#常见问题)
- [工作原理](#工作原理)
- [存档管理](#存档管理)
- [Steam 模拟层](#steam-模拟层)
- [已知边界](#已知边界)
- [回滚](#回滚)
- [致谢](#致谢)
- [许可证](#许可证)

---

## 它解决什么问题

OBT 客户端有硬性在线依赖，关服后表现为三类错误：

| 错误码 | 触发点 | 真实原因 |
|---|---|---|
| `R1118-0-0-FFFFFFFF` | 标题画面 | 取不到 `/systems/<title>/<rev>/system.json` 启动配置 |
| `ES_403` | 主页 / 大厅前 | CDN banner 签名 URL 过期；或 S3 预签名上传地址过期 |
| `EA_19e1a` / `EA_19e615` | 建房间 / 进大厅 | WebSocket 通知通道建不起来，会话被遣返 |

关键发现：**OBT 的有效期不存在客户端里，而在服务器下发的 JSON 中**。

```json
// system.json → custom_property (base64 解码后)
{ "obt_info": { "start_time": 1796963400, "end_time": 1797310800 }, ... }
```

把 `end_time` 改成 2050，客户端就永远认为 OBT 仍在进行中。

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

## 获取游戏本体

本项目**只提供本地服务桩，不包含游戏本体**。OBT 结束后 Steam 商店页已下架，无法正常"安装"，
但服务器上的 depot 数据仍在，可以用 Steam 控制台的 `download_depot` 直接拉取。

> 前提：你的账号**参加过这次 OBT**（领过或下载过即可）。没有授权记录的账号拉不下来，
> 这是 Steam 的授权校验，与工具无关。

### 一条命令

Win+R 打开 `steam://open/console` 进入 Steam 控制台，粘贴：

```
download_depot 3065170 3065171 7366247417213310032
```

| 参数 | 值 | 说明 |
|---|---|---|
| AppId | `3065170` | Monster Hunter Wilds: Ascendance Beta test |
| DepotId | `3065171` | 唯一的内容 depot |
| ManifestId | `7366247417213310032` | 测试期最后一版，即 OBT 客户端 |

总大小 **55,768,070,797 字节（约 52 GB）**，其中两个主包占绝大部分：

```
re_chunk_000.pak              36.2 GB
re_chunk_000.pak.sub_000.pak  18.7 GB
```

> 如果提示 manifest 已失效，去掉第三个参数（`download_depot 3065170 3065171`），
> Steam 会自动取当前可用的那一版。

### 文件会下到哪

```
<Steam 安装目录>\steamapps\content\app_3065170\depot_3065171\
```

这个目录**不是**常规的游戏安装位置（`steamapps\common\`），它是 `download_depot` 专用的
暂存区，文件名和结构与正式安装完全一致，可以直接当游戏目录用。

### ⚠️ 填路径时只能填到 `depot_3065171` 这一层

这是最容易卡住的一步。工具靠「目录里有没有 `MonsterHunterWilds.exe`」来定位游戏，
所以**只有最里层能识别**：

| 你填的路径 | 结果 |
|---|---|
| `...\content\app_3065170\depot_3065171` | ✅ 正确 |
| `...\content\app_3065170` | ❌ 找不到 |
| `...\steamapps` | ❌ 找不到 |
| `...\steamapps\common` | ❌ 找不到 |

菜单 `[5]` → `[5]` 同步目录时，把 `depot_3065171` 文件夹**直接拖进窗口**最省事。
也可以命令行指定：

```powershell
powershell -ExecutionPolicy Bypass -File "_kit\kit\steam.ps1" -InitOnly `
  -GameDir "<Steam>\steamapps\content\app_3065170\depot_3065171"
```

### 下完先核对这两个文件

```powershell
$g = "<Steam>\steamapps\content\app_3065170\depot_3065171"
Get-ChildItem $g -Filter "steam_api64*" | Select-Object Name, Length
Get-ChildItem $g -Filter "*.pak*" | Select-Object Name, @{n='GB';e={[math]::Round($_.Length/1GB,2)}}
```

期望结果：

| 文件 | 大小 | 说明 |
|---|---|---|
| `steam_api64.dll` | **298,384 字节** | 原版，**必须保持这个值** |
| `MonsterHunterWilds.exe` | 约 359 MB | 存在即可 |
| `re_chunk_000.pak` | 约 33.7 GB | 主资源包 |
| `re_chunk_000.pak.sub_000.pak` | 约 17.5 GB | 资源包分卷 |

> `steam_api64.dll` **本来就在 depot 里**，不需要另找，更不要换成 Goldberg 的 7.5 MB 版本 ——
> MHWilds 上会崩 `0xC0000005`。详见 [Steam 模拟层](#steam-模拟层)。

### depot 里没有、但会自然出现的文件

下完发现下面这些"缺失"是正常的，不用补：

| 文件 | 何时出现 |
|---|---|
| `steam_appid.txt` | 工具写入（AppId） |
| `config.ini` / `shader.cache2` | 游戏首次运行生成 |
| `steam_api64.dll.orig` | 只有装过 regular 模式才有备份，没有反而说明没被污染 |
| `dinput8.dll` 等 REF 文件 | 用户自行安装的 mod |

### 想让 Steam 认可这份安装（可选）

`download_depot` 下载的包体 Steam 不认，库里看不到。如果你希望它显示为"已安装"、
能点"验证游戏文件的完整性"，需要手动补一个 `appmanifest_3065170.acf`。

> **一般不需要做这一步** —— 本工具用 loader 直接启动，绕开 Steam 的安装状态判断。
> 只有你想用 Steam 的校验功能核对文件完整性时才需要。

做法：关闭 Steam → 在 `steamapps\` 下新建 `appmanifest_3065170.acf` →
启动 Steam → 右键游戏 → 属性 → 已安装文件 → 验证完整性。

<details>
<summary>点开看 appmanifest 模板</summary>

```vdf
"AppState"
{
	"appid"		"3065170"
	"Universe"		"1"
	"name"		"Monster Hunter Wilds: Ascendance Beta test"
	"StateFlags"		"4"
	"installdir"		"MonsterHunterWildsBetatest"
	"SizeOnDisk"		"55768070797"
	"buildid"		"27268933"
	"LastOwner"		"填你自己的 SteamID64（17 位数字）"
	"InstalledDepots"
	{
		"3065171"
		{
			"manifest"		"7366247417213310032"
			"size"		"55768070797"
		}
	}
	"UserConfig"
	{
		"language"		"schinese"
	}
}
```

</details>

> 注意 `installdir` 必须与游戏文件夹名一致。如果你把包体放在 `steamapps\common\` 下，
> 文件夹要命名为 `MonsterHunterWildsBetatest`；放在 `content\app_3065170\depot_3065171`
> 则 Steam 不会扫描到，这个办法只对 `common` 下的安装有效。

### 磁盘空间

预留 **60 GB 以上**。如果用 `download_depot` 下到 `content` 再移动，过程中会短暂占用双份空间。

---

## 快速开始

### 环境要求

- Windows 10 / 11 x64
- Python 3.11+（安装时勾选 Add to PATH）
- 首次运行自动 `pip install msgpack h2 cryptography`

### 方式一：用菜单（推荐）

双击 `Start.cmd`，**首次使用按这五步走**：

| 步骤 | 选什么 | 做什么 |
|---|---|---|
| 1 | `[1]` 一键安装 | 生成证书 → 装 CA（用户级，不弹 UAC）→ 写 hosts（弹一次 UAC） |
| 2 | `[2]` 起桩 | **只**启动 443 上的本地服务桩，**不会启动游戏** |
| 3 | `[5]` → `[1]` | 进 Steam 伪装子菜单，**校验** steamclient 模式是否就绪 |
| 4 | `[5]` → `[5]` | **同步游戏目录**：按当前游戏路径重新生成 `ColdClientLoader.ini` |
| 5 | `[5]` → `[2]` | 用 **steamclient 模式**注入启动游戏 |

> `[5]` 是子菜单，`[1]`/`[5]`/`[2]` 都是**在子菜单里**选的，子菜单里操作完选 `[0]` 才回主菜单。
> 之后每次玩只要 `[2]` 起桩 → `[5]` → `[2]` 启动。

**为什么不能直接双击 `MonsterHunterWilds.exe`**：游戏用的是原版 `steam_api64.dll`，
直接跑会走真实 Steam 认证，而 OBT 的 AppId `3065170` 已关服 —— 会在极早期崩溃，
桩连一个请求都收不到。必须由 loader 注入 `steamclient64.dll` 绕过认证。

启动前的准备（放模拟层文件、确认 `steam_api64.dll` 保持原版）见 [Steam 模拟层](#steam-模拟层)。

### 方式二：命令行

```powershell
# 1) 生成并信任 CA（用户级，不需要管理员）
python _b/certs/make_certs.py
certutil -addstore -user Root "_b\certs\ca\rootCA.crt"

# 2) 重定向 15 个域名（需要管理员）
powershell -ExecutionPolicy Bypass -File "_b\tools\install_hosts.ps1"

# 3) 起桩（只起桩，不启动游戏）
powershell -ExecutionPolicy Bypass -File "_b\run_server.ps1"

# 4) 自测（期望 4/4 域名 CN 匹配）
python _b\selftest.py

# 5) 按当前游戏目录生成 loader 配置
powershell -ExecutionPolicy Bypass -File "_kit\kit\steam.ps1" -InitOnly

# 6) 用 loader 启动游戏（工作目录必须是 loader 所在目录）
$d = "_b\steam_emu\steamclient_mode"
Start-Process "$d\steamclient_loader_x64.exe" -WorkingDirectory $d
```

### 关于 443 端口

hosts 只能改 IP、改不了端口，客户端请求的是 `https://…:443`，所以桩必须占 443。
绑定地址在 `_b/stub/bind.conf` 一行里配置，所有脚本共用：

```
0.0.0.0 443
```

**默认绑 `0.0.0.0` 而不是 `127.0.0.1`**：游戏实际连的是 `127.1.33.7` 这类非标准回环地址，
只绑 `127.0.0.1` 收不到游戏流量。

> **监听地址 ≠ hosts 目标地址**。`0.0.0.0` 是监听地址，但 hosts 里不能写 `0.0.0.0`
> （不是合法目标 IP）。`install_hosts.ps1` 会自动换算成 `127.0.0.1` 再写入。

**端口被占用怎么办**（常见占用者：`steamcommunity_302`、加速器、本地代理）：

| 做法 | 操作 | 适用 |
|---|---|---|
| 让出端口 | 退出占用程序 | 推荐，最干净 |
| 换回环地址 | `bind.conf` 改 `127.0.0.2 443`，重跑 `[1]` | 占用程序不能停 |

第二种可行是因为 Windows 整个 `127.0.0.0/8` 都是回环地址，各占各的互不冲突。
**改完必须重跑 `install_hosts.ps1`**，否则 hosts 还指向旧 IP。

查看谁占着 443：

```powershell
Get-NetTCPConnection -LocalPort 443 -State Listen | Select-Object LocalAddress,OwningProcess
```

> 加速器会在启动时重写 hosts。被改掉就用 `_b\tools\hosts_guard.ps1` 守护，每 3 秒自检恢复。

---

## 菜单说明

菜单顶部实时显示**桩 / hosts / CA** 三项状态，进了就知道缺什么。

| 选项 | 实际做的事 |
|---|---|
| **1 一键安装** | 检查 Python/msgpack → 生成证书 → 装 CA（用户级，不弹 UAC）→ 写 hosts（弹一次 UAC） |
| **2 起桩** | 前置校验 → 起桩 → 自检证书。**只起桩，不启动游戏** |
| **3 停止** | 关掉 443 上的桩进程 |
| **4 状态** | 桩 / hosts / CA / 端口 / 最近日志一次看全 |
| **5 Steam 伪装** | 子菜单：`[1]` 校验 → `[5]` 同步游戏目录 → `[2]` 用 `steamclient` 模式启动游戏；`regular` 模式仅作备选并带警告 |
| **6 时间与 OBT** | 体检 OBT 窗口、JWT 过期、响应时间字段；加 `-Fix` 一键修复 |
| **7 卸载** | 停桩 → 移除 hosts（UAC）→ 卸 CA。**想恢复官方联网就用这个** |
| **8 日志** | 打开日志目录 |
| **9 存档转换** | 在 Steam 在线期存档与离线工具包存档之间转换 SteamID，自动识别两侧 ID 并备份 |

**「时间与 OBT」具体做什么**：关服后客户端会因时间窗口过期拒绝进入，不同时区还有额外偏差。这个选项会——

1. 把 `obt_info` 的 `start_time`/`end_time` 改成 2023-11 ~ 2050-01
2. 把 `rebe_token` 的 `exp` 推到远期（只改 payload，签名段保留）
3. 递归扫描响应里的 `StartTime`/`EndTime`/`Expire*` 等**窗口**字段并安全化；
   `elapsed`/`duration`/`timeout` 这类**时长**字段不动
4. 确认桩返回真实 UTC `Date` 头

修完后客户端看到的时间与本地时区无关。

---

## 常见问题

### 一键安装：依赖装不上、四个源全部「退出码 9009」

**多半不是网络问题，而是脚本调到的 `python` 不是真正的 Python。**

Windows 10/11 默认在用户 PATH 里放了一个 0 字节的 `%LOCALAPPDATA%\Microsoft\WindowsApps\python.exe`
（Microsoft Store 的应用执行别名）。如果安装 Python 时没勾 **Add python.exe to PATH**，
`python` 命令就会命中这个占位符：它执行后立刻返回退出码 9009、没有任何输出，
于是界面显示 `Python 未知`，四个 pip 源逐个报「退出码 9009」。

**v1.0.14 起脚本会自动绕过它**：依次尝试 `py -3` 启动器、PATH 里的 python/python3、
注册表 `PythonCore` 和常见安装目录，逐个实测可用才采用；安装界面会显示实际使用的解释器路径
（例如 `Python 3.11  C:\Users\...\Programs\Python\Python311\python.exe`）。

如果仍提示「找不到可用的 python」，任选其一：

1. 重装 Python（[python.org](https://www.python.org/downloads/) 安装包），安装时勾选 **Add python.exe to PATH**；
2. 把已安装的 Python 目录加入 PATH（通常是 `%LOCALAPPDATA%\Programs\Python\Python3xx\`）；
3. 打开 设置 → 应用 → 高级应用设置 → 应用执行别名，关闭 `python.exe` / `python3.exe` 后重开本窗口。

### 和 Steam 客户端、REFramework 能一起用吗

**能，本项目支持与 Steam 客户端、[REFramework](https://github.com/praydog/REFramework) 一起使用。**
`steamclient` 模式保留游戏原版 `steam_api64.dll` 不动，Steam 客户端可以照常开着；
REF 的 `dinput8.dll` 也不受影响，两边不冲突。

**但有一个副作用**：桩和 hosts 重定向生效期间，**本机的《荒野》会卡在「正在连接服务器」**。
原因是要连的域名全被 hosts 指向了本地桩，而桩只回放 OBT 的数据。这是预期行为，不是故障。

想恢复正常联网（去玩正式版、或要用 Steam 联机）：

| 做法 | 操作 |
|---|---|
| **还原（推荐）** | 菜单 `[7]` 卸载 —— 停桩 + 移除 hosts 重定向 + 卸根证书，一次到位 |
| 只去掉 hosts | 菜单 `[3]` 停桩后，运行 `_b\tools\uninstall_hosts.ps1`（保留 CA） |

> 卸载只动 hosts / 根证书 / 桩，**不碰游戏文件、模拟层二进制和存档**；
> 下次要用重新跑 `[1]` 一键安装 → `[2]` 起桩 → `[5]` → `[2]` 启动即可。
>
> 另外：排查崩溃时建议先临时关掉 REF 的 MOD，它自身的报错会盖住真实原因。

### 国家列表 / 协议页显示空白

**列表为空不代表流程卡死，能点过去就继续。**

清空存档后走全新玩家路径时，有两处 UI 会误导人：

| 环节 | 现象 | 正确操作 |
|---|---|---|
| 选国家 / 地区 | 列表**显示为空** | 直接点中间按钮即可通过 |
| 用户协议 | 三个按钮，界面可能空白 | **只点中间那个** |

用户协议页三个按钮的实测结果：

| 位置 | 结果 |
|---|---|
| 左边 | ❌ **闪退** |
| 右边 | 弹出「同意分析协议」确认框 |
| **中间** | ✅ **直接进入** |

> `countries` 的正确响应形态是**对象包数组**：
> `{"language":"zh-hans","countries":[{"country_code":"CN","country_name":"中国"}]}`。
> 直接返回纯数组 `[{...}]` 会让客户端**不再请求后续接口**，退回「无法连接至网络」。

### 手柄没反应

**Xbox 手柄（XInput）即插即用；PS5、Switch 手柄需要先转成 XInput。**

原因：游戏通过 Steam Input 读手柄，而模拟层 Windows 端的手柄后端（libgamepad）
**只调用 `XInputGetState`，没有任何 HID 枚举代码**——所以看不见走 HID 的 DualSense、Switch Pro。
限制不在游戏侧：游戏自带的 `actionManifest` 声明了六种手柄类型，只要数据进到 XInput 槽位就能识别。

| 手柄 | 直连 | 需要中转 | 推荐工具 |
|---|---|---|---|
| Xbox One / Series / 360 / Elite | ✅ | — | — |
| PS5 DualSense | ❌ | ✅ | [DualSenseX](https://github.com/Paliverse/DualSenseX) 或 [DS4Windows](https://github.com/Ryochan7/DS4Windows) |
| PS4 DualShock 4 | ❌ | ✅ | DS4Windows |
| Switch Pro / NS2 Pro | ❌ | ✅ | [BetterJoy](https://github.com/Davidobot/BetterJoy) 或 DS4Windows |

**中转方案**：装 [ViGEm Bus 驱动](https://github.com/nefarius/ViGEmBus/releases)（需重启）→
装中转工具 → 启用「模拟 Xbox 360 手柄」→ 正常启动游戏。

代价：键位图标变 Xbox 的 A/B/X/Y、触摸板与陀螺仪不可用、HD 震动与自适应扳机丢失。

**Xbox 手柄也没反应时按顺序查**：

1. 跑下面这段确认 XInput 能看见它（`rc=0` 表示已连接）
2. 确认 `_b\steam_emu\steamclient_mode\steam_settings\` 下有 `controller\controls.txt`
   和含 `steam_input=1` 的 `configs.app.ini`（菜单 `[5]` 会自动补，状态栏显示「手柄: 已启用」）
3. 菜单 `[4]` 看「CA 一致性」，不一致会 R1152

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

> **配置目录是 `steamclient64.dll` 所在目录，不是游戏目录。** 放游戏目录完全无效。

### 地图键和菜单键是反的（v1.0.9 及更早）

按 View（左小键）出菜单、按 Menu（右小键）出地图 —— v1.0.10 起已修正。

原因是 `controls.txt` 里两个动作名写反了。游戏 `actionManifest` 的实际绑定是
`button_escape`（View）→ `CRight`、`button_menu`（Menu）→ `CLeft`，所以正确写法：

```
CLeft=BACK      # 菜单
CRight=START    # 地图
```

> **装过旧版的话脚本不会自动覆盖**（`controls.txt` 存在时直接跳过），
> 必须手动改 `steam_settings\controller\controls.txt` 这两行再重启游戏。

---

## 工作原理

```
游戏客户端
   │  hosts 重定向（15 个域名 → 本地回环）
   ▼
本地 TLS 桩 :443  ── HTTPS(自签 CA) ──► HTTP 路由 / WebSocket 桩
   │
   ├─ routes.json    按 host+method+path 回放录制的 msgpack 响应
   ├─ S3 通配        PUT/GET 一律 200（吃掉预签名上传）
   └─ WS 本地桩      101 握手 + 回显 Sec-WebSocket-Protocol + 回 pong
```

录制与回放分离：`--upstream-live` 时转发到真实服务器并全程录像；默认纯本地回放。

### 六个关键实现细节

**① 证书 SAN 必须含 IP，桩要绑 `0.0.0.0`**

客户端实际连的是 `127.1.33.7`（不是 `127.0.0.1`），且**不带 SNI**。无 SNI 连接会落到
default 证书上，若 SAN 里没有对应 IP，客户端按 IP 校验失败后会**静默关闭连接、连 HTTP 请求都不发**
—— 日志上看起来就像「握手成功但被 pinning 拒绝」，曾长期误判。

因此 `_b/certs/leaf/_default.crt` 的 SAN 必须含回环 IP，且 `make_context()` 要把无 SNI 连接交给它。

**② 路由回退要避开通配 `*`**

不带 SNI 时 `Host` 头就是 IP，按 host 查不到路由，需跨 host 按路径回退。但 `hjm` 有条 `*` 规则
返回空 `{}`，回退时会抢先命中，导致**所有请求返回 2 字节 `{}`**（日志仍显示 `HIT`，极难发现）。

正确顺序：①按 host 精确查 → ②跨 host **只认精确路径且须唯一命中** → ③最后才回落通配。

**③ S3 预签名上传要吃掉**

`hunter/profile/update` 返回 AWS 预签名 URL（10 分钟有效），客户端拿它 PUT 存档。
S3 域名接进桩、PUT 一律回 200，否则客户端卡在这里不发 `/auth/ticket`，后续 WS 全部不会建立。

**④ WebSocket 子协议必须回显**

握手带 `Sec-WebSocket-Protocol: access_token, <Ticket>`。不回 `access_token` 的话客户端
**62 毫秒就断开**，房间创建报 `EA_19e1a`。

**⑤ CDN banner 要清空**

`delivery_data/get` 里的 `TitleBannerInfo[].DownloadUrl` 过期后 403 会被当成致命错误（`ES_403`）。
把 `TitleBannerInfo` 置空即可，UI 只是少个横幅。

**⑥ 已支持 HTTP/2 与多语言**

- **HTTP/2**：真实服务器在同时提供 `h2` 与 `http/1.1` 时优先选 h2。桩的 ALPN 为 `["h2", "http/1.1"]`，
  复用同一套 `routes.json` 回放逻辑。
- **多语言**：接口路径里带语言段（如 `/v1/consent/countries/zh-hant`）。桩做**语言无关匹配**
  并按请求语言重写 `language`/`title`/`body`/`country_name`，已内置 14 种语言，
  表里没有的回落到简体中文。**新增语言只需改 `CONSENT_TEXT`，不用动 `routes.json`。**

### 目录结构

```
_b/
├─ certs/make_certs.py      CA + 逐域名证书（增量签发，不重建 CA）
├─ stub/stub_server.py      TLS 桩：HTTP 路由 / WebSocket / 录制 / 多语言
├─ stub/bind.conf           绑定地址（IP PORT），所有脚本共用
├─ stub/hosts_domains.txt   hosts 域名清单（唯一来源，15 条）
├─ stub/routes.json         脱敏后的回放表
├─ tools/install_hosts.ps1  hosts 重定向（带备份）
├─ tools/hosts_guard.ps1    hosts 守护
├─ tools/switch_mode.ps1    在线 / 离线切换（带进程保护）
├─ selftest.py              证书链 + SNI + msgpack 自测
└─ steam_emu/               Steam 模拟层
```

---

## 存档管理

### 存档位置

游戏不写自己的目录，存档由 Steam 模拟层托管：

```
%APPDATA%\GSE Saves\3065170\remote\win64_save\
```

里面有 4 个文件：`SS4_data00-1.bin`（主存档，约 97 KB）和三个 `Slot.bin`（各约 193 KB）。
AppId 也可从游戏目录的 `steam_appid.txt` 读到。

### 备份

```powershell
$src = "$env:APPDATA\GSE Saves\3065170"
$dst = "$env:USERPROFILE\Desktop\MHWilds-save-backup-$(Get-Date -Format 'yyyyMMdd-HHmmss')"

New-Item -ItemType Directory -Force -Path $dst | Out-Null
Copy-Item -Path "$src\*" -Destination $dst -Recurse -Force

# 核对文件数与总字节数，两边必须一致
Get-ChildItem $src -Recurse -File | Measure-Object Length -Sum
Get-ChildItem $dst -Recurse -File | Measure-Object Length -Sum
```

**务必先备份再清空**，存档被新进度覆盖后无法找回。

### 从 Steam 在线期存档转换过来（菜单 `[9]`）

OBT 在线期间游戏由**真正的 Steam** 托管存档，路径和现在不同，SteamID 也不同：

| | 在线期（Steam） | 现在（离线工具包） |
|---|---|---|
| 路径 | `<Steam>\userdata\<SteamID32>\3065170\remote\win64_save\` | `%APPDATA%\GSE Saves\3065170\remote\win64_save\` |
| 文件名 | `data00-1.bin` / `data001Slot.bin` | `SS4_data00-1.bin` / `SS4_data002Slot.bin` |
| 加密密钥 | 绑定**你自己的** SteamID | 绑定工具包**固定的** SteamID |

两侧都是同一个 RE Engine DSSS 容器，**结构完全相同，只有密钥不同**。所以转换就是
「用源 ID 解密 → 用目标 ID 重新加密」，不改动存档内容、文件字节数不变。

**菜单 `[9]` 会自动完成这些事**：

1. 找到两侧的存档目录（Steam 侧会读注册表、`libraryfolders.vdf` 和所有账号目录）
2. **自动识别两边的 SteamID** —— 不读配置文件，而是拿候选 ID 逐个**试解**，
   `ChecksumError` 即排除，解密成功才算数。这样即使配置与实际不符也能正确反推
3. 预览会动哪些文件，确认后才写入
4. 写入前把目标侧现有存档备份到 `_backup\saves-convert-<时间戳>\`
5. 转换后立即用新 ID 回解校验，明文必须完全一致

**注意**：Steam 目录里可能同时存在**不同年代**的存档，而且文件名前缀**不是**可靠的分代标志：

| 文件名 | 实际年代 | 结构 |
|---|---|---|
| `data00-1.bin` / `data001Slot.bin` | 2025-02 | 旧布局（槽位字段 3） |
| `SS4_data00-1.bin` / `SS4_data002Slot.bin` | 2026-12 | 当前布局（槽位字段 211） |

两种前缀可能同时存在。工具**按存档结构自动分组**：先解密每个候选文件、读出槽位字段数
与元数据表元素数，然后只挑出与目标侧结构一致的那一组（连同它的元数据文件），
其余文件跳过并明确列出。这样既不会把两代混在一起，也不会漏掉真正的当代存档。

如果目标侧还有**旧代残留的槽位文件**，工具会在写入新存档后自动清理（清理前先备份），
否则残留文件会让游戏报 `CSE-00200-0-0`。

也可以直接命令行调用：

```powershell
# 只查看两侧位置与 SteamID
powershell -ExecutionPolicy Bypass -File "_kit\kit\transfer.ps1" -Status

# 预览 / 执行
powershell -ExecutionPolicy Bypass -File "_kit\kit\transfer.ps1" -Steam2Gse -DryRun
powershell -ExecutionPolicy Bypass -File "_kit\kit\transfer.ps1" -Steam2Gse
```

> **旧结构提醒**：只有当两侧存档属于**同一代游戏**时才能转换。工具会比对槽位字段数
> 与元数据表元素数，不兼容就直接拒绝（退出码 5）并给出对照，不会写入任何文件。
> 详见下一节。

### ⚠ 为什么在线期存档转过来可能进不去（CSE-00200-0-0）

**换密钥只改加密身份，不改存档结构。** OBT 客户端被多次更新，存档布局跟着长：

| | 在线期（2025-02） | 当前版本 |
|---|---|---|
| `data00-1.bin` 明文 | 308,900 B（表元素数 **22**） | 688,916 B（元素数 **35**） |
| 角色槽位字段数 | **3** | **211** |

差异的起点在明文偏移 **+36**：那里的 u32 是「后面那张表的元素个数」，它决定整个明文长度。
在线期是 22，当前是 35 —— 结构整体不同。

把旧结构存档换密钥塞进当前版本，游戏会在加载时直接拒绝：

```
The saved data has failed to load due to an error.
CSE-00200-0-0
```

**这个错误与密钥无关**：容器解密是完全成功的，只是内容布局对不上。

**工具现在的行为**：转换前会比对两侧的槽位字段数与元数据元素数，
**不兼容就直接拒绝**（退出码 5）并给出对照，不会写入任何文件。

**正确的做法**：只有「同一代游戏」产生的存档之间才能转换。想迁移在线期进度，
必须用当年那个版本的游戏重新导出，或者接受重新开始。

> 如果已经被旧结构覆盖过，从 `_backup\saves-*` 里把原来的 4 个文件拷回
> `%APPDATA%\GSE Saves\3065170\remote\win64_save\` 即可恢复。

### 从零重置（验证全新玩家路径）

```powershell
# 只删 win64_save 里的文件，保留目录本身
$saves = "$env:APPDATA\GSE Saves\3065170\remote\win64_save"
Get-ChildItem $saves -File -Force | Remove-Item -Force
```

存档是客户端本地的，**服务器侧不存任何存档**（S3 通配对所有 PUT/GET 都回空 200），
所以清空本地就等于真正从头开始，不用清 `routes.json`、也不用重装证书。

**如何确认真的从零开始**：画面会停在「调整画面亮度 2/3 — 最高亮度」，这是全新存档才有的
初次设置流程。如果直接进了大厅并看到存档选择，说明清空没生效（检查是否删错目录，或游戏没完全退出）。

日志里也会出现只有首次启动才请求的接口：

```
GET  /v1/consent/countries/<lang>                  278 B
GET  /v1/consent/restrictions/                      60 B
GET  /v1/consent/documents/EAR-BX-WW/<lang>/over   267 B
GET  /consents/EAR-BX-WW/analysis/1/<lang>.json    372 B
POST /auth/login                                   291 B
```

### 恢复备份

```powershell
$backup = "$env:USERPROFILE\Desktop\MHWilds-save-backup-<时间戳>"
$saves  = "$env:APPDATA\GSE Saves\3065170\remote\win64_save"

Get-ChildItem $saves -File -Force | Remove-Item -Force      # 先清掉新档
Copy-Item -Path "$backup\*" -Destination $saves -Recurse -Force
```

游戏运行中不要覆盖存档，先退出游戏再恢复。

---

## Steam 模拟层

官方关服后需要模拟 Steam 环境才能启动游戏。**有两种实现方式，本项目只用其中一种 —— 选错会崩。**

| 模式 | 做法 | 本项目状态 |
|---|---|---|
| **`steamclient` 模式** | 保留游戏**原版** `steam_api64.dll`，由 loader 注入 `steamclient64.dll` | ✅ **推荐，实测走通的唯一路径** |
| `regular` 模式 | 用 Goldberg 的 DLL **替换**游戏原版 | ❌ **MHWilds 上会崩 `0xC0000005`** |

> **这是最容易踩的坑**：网上大多数 Goldberg 教程讲的是替换 DLL，但 MHWilds 不能这么做。
> 游戏目录里的 `steam_api64.dll` 必须保持**原版 298,384 字节**不变。

### 准备 `steamclient_mode/`

本仓库**不分发**这些二进制（版权原因）。从
[gse_fork releases](https://github.com/alex47exe/gse_fork/releases) 下载
**experimental steamclient 构建**，把下列文件放进 `_b\steam_emu\steamclient_mode\`：

```
steamclient.dll          steamclient64.dll
ColdClientLoader.ini     steamclient_loader_x32.exe
steamclient_loader_x64.exe
GameOverlayRenderer.dll  GameOverlayRenderer64.dll   （建议一并放入）
```

### 配置并启动

`ColdClientLoader.ini` **不用手写**：菜单 `[5]` → `[5]`（同步游戏目录）会按当前游戏路径
自动生成，`AppId` 固定写 `3065170`。生成出来的内容形如：

```ini
[SteamClient]
Exe=E:\SteamLibrary\steamapps\common\MonsterHunterWildsBetatest\MonsterHunterWilds.exe
ExeRunDir=E:\SteamLibrary\steamapps\common\MonsterHunterWildsBetatest
AppId=3065170
```

然后菜单 `[5]` → `[1]` 校验 → `[2]` 启动。或命令行（**工作目录必须是 loader 所在目录**）：

```powershell
# 生成/更新 ini（换成你的游戏路径）
powershell -ExecutionPolicy Bypass -File "_kit\kit\steam.ps1" -InitOnly -GameDir "E:\SteamLibrary\steamapps\common\MonsterHunterWildsBetatest"

$d = "_b\steam_emu\steamclient_mode"
Start-Process "$d\steamclient_loader_x64.exe" -WorkingDirectory $d
```

确认没有误用 regular 模式：

```powershell
Get-ChildItem "E:\SteamLibrary\steamapps\common\MonsterHunterWildsBetatest" -Filter "steam_api64*" |
  Select-Object Name, Length     # 应为 298,384
```

> **两种模式的配置目录不同**：`steamclient` 模式在 `steamclient64.dll` 旁边；
> `regular` 模式是游戏目录下的 `steam_settings/`。**不要混用。**

---

## 已知边界

| 项 | 状态 |
|---|---|
| HTTP 接口 | 已回放，覆盖登录 → 大厅 → 建房间 → 任务 → 结算 |
| 语言 | 14 种已支持；未收录的语言回落到简体中文 |
| WebSocket | 本地桩握手 + 心跳；业务帧只记录不回放（客户端不等响应） |
| 房间协议 | 43 字节自定义二进制，仅做状态上报，未解析语义 |
| 证书 pinning | 未遇到；若客户端校验内置 CA，需额外 hook |
| 手柄（Xbox） | ✅ 即插即用 |
| 手柄（PS5 / NS2） | ❌ 不支持直连，需 ViGEm 转 XInput |
| 私人大厅 | 创建仍会失败；单人在线不受影响 |
| 与 Steam 客户端 / REFramework 共存 | ✅ 可共存；但桩生效期间本机荒野会卡在「正在连接服务器」，用菜单 `[7]` 卸载还原 hosts 即恢复 |

---

## 回滚

**首选菜单 `[7]` 卸载**：停桩 → 移除 hosts 重定向（UAC）→ 卸根证书，一步到位。
不想连 CA 一起卸，只想去掉 hosts 重定向、让《荒野》恢复官方联网时，也可以单独跑：

```powershell
powershell -ExecutionPolicy Bypass -File "_b\tools\uninstall_hosts.ps1"
```

完整还原（含证书）：

```powershell
powershell -ExecutionPolicy Bypass -File "_b\tools\uninstall_hosts.ps1"
powershell -ExecutionPolicy Bypass -File "_b\tools\uninstall_ca.ps1"
Get-NetTCPConnection -LocalPort 443 -State Listen | ForEach-Object { Stop-Process -Id $_.OwningProcess -Force }
```

> 最后那条按端口杀进程**可能误伤占着 443 的无关程序**（`steamcommunity_302`、加速器）。
> 稳妥做法是用菜单 `[3]` 停止 —— 它只认命令行含 `stub_server.py` 的进程。

---

## 致谢

- [**OranImp/mhwilds-offline-lab**](https://github.com/OranImp/mhwilds-offline-lab) — **本项目的上游**。
  最初的桩框架、路由录制思路与协议分析起点均来自这里
- [REFramework](https://github.com/praydog/REFramework) — 运行时脚本与内存访问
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
