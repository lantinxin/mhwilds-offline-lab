# Steam 模拟层

[← 返回 README](../README.md)

官方关服后需要模拟 Steam 环境才能启动游戏。**有两种实现方式，本项目只用其中一种 —— 选错会崩。**

| 模式 | 做法 | 本项目状态 |
|---|---|---|
| **`steamclient` 模式** | 保留游戏**原版** `steam_api64.dll`，由 loader 注入 `steamclient64.dll` | ✅ **推荐，实测走通的唯一路径** |
| `regular` 模式 | 用 Goldberg 的 DLL **替换**游戏原版 | ❌ **MHWilds 上会崩 `0xC0000005`** |

> **这是最容易踩的坑**：网上大多数 Goldberg 教程讲的是替换 DLL，但 MHWilds 不能这么做。
> 游戏目录里的 `steam_api64.dll` 必须保持**原版 298,384 字节**不变。

---

## 准备 `steamclient_mode/`

本仓库**不分发**这些二进制（版权原因）。做法是下载 gse_fork 的发布附件，**整目录复制过去**，
不用逐个挑文件，也就不容易漏：

1. 打开 [gse_fork releases](https://github.com/alex47exe/gse_fork/releases)，下载附件 `emu-win-release.7z`
2. 解压，得到 `release\` 目录（里面有 `experimental`、`regular`、`steamclient_experimental` 等）
3. 把 **`release\steamclient_experimental\` 里的所有内容**复制进 `_b\steam_emu\steamclient_mode\`

```powershell
# 在解压出来的 release 目录的上一级执行；把目标路径换成你的工具包位置
Copy-Item "release\steamclient_experimental\*" "_b\steam_emu\steamclient_mode\" -Recurse -Force
```

复制完成后，`steamclient_mode\` 里应该有这些文件：

```
steamclient.dll                  steamclient64.dll
steamclient_loader_x32.exe       steamclient_loader_x64.exe
GameOverlayRenderer.dll          GameOverlayRenderer64.dll
extra_dlls\steamclient_extra_x32.dll
extra_dlls\steamclient_extra_x64.dll
ColdClientLoader.ini              ← 压缩包自带的原版模板
README.experimental_steamclient.md
dll_injection.EXAMPLE\            ← Goldberg 的注入示例，用不到，留着也无害
```

> **`ColdClientLoader.ini` 会被拷进来的原版模板覆盖**，里面的 `Exe` 是
> `steamapps\common\game_folder\game.exe`、`AppId` 为空。**复制完必须接着跑一次菜单
> `[5]` → `[5]`（同步游戏目录）**，按本机游戏路径重新生成，否则 loader 找不到游戏。
> 不想覆盖就跳过这个文件：`Copy-Item ... -Exclude ColdClientLoader.ini`。

---

## 配置并启动

`ColdClientLoader.ini` **不用手写**：菜单 `[5]` → `[5]`（同步游戏目录）会按当前游戏路径
自动生成，`AppId` 固定写 `3065170`。**刚复制完模拟层文件时尤其要跑这一步**，
它会覆盖掉压缩包自带模板里的占位路径。生成出来的内容形如：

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

## 手柄配置文件在哪

`steamclient` 模式的配置目录是 **`steamclient64.dll` 所在目录**（即
`_b\steam_emu\steamclient_mode\steam_settings\`），**不是游戏目录**。放游戏目录完全无效。

菜单 `[5]` 会自动补 `controller\controls.txt` 与含 `steam_input=1` 的 `configs.app.ini`。
手柄不识别时见 [排错 · 手柄没反应](排错.md#手柄没反应)。
