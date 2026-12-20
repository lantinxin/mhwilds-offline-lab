# steamclient 模式 —— 这里要放什么

> 本目录在仓库里**只保留说明、模板和目录结构**。
> 真正的模拟器二进制（约 55 MB）因版权原因**不随仓库分发**，需要你自己放进来。

---

## 为什么用这个模式

MHWilds 上**用 Goldberg 的 `steam_api64.dll` 替换游戏原版 DLL 会崩 `0xC0000005`**
（已做 4 次 A/B 对照实验确认，见 `交接文档.md` 第九节）。

可用的是 **steamclient 注入模式**：游戏原版 `steam_api64.dll`（298,384 字节）**保持不动**，
由 `steamclient_loader_x64.exe` 启动游戏并注入 `steamclient64.dll`。

| 模式 | 做法 | MHWilds 上 |
|---|---|---|
| **steamclient** | 保留原版 DLL，loader 注入 | ✅ **可用** |
| regular | 用 Goldberg DLL 替换原版 | ❌ 崩 `0xC0000005` |

---

## 需要放哪些文件

从 [gse_fork releases](https://github.com/alex47exe/gse_fork/releases) 下载附件
`emu-win-release.7z`，解压后把 **`release/steamclient_experimental/` 里的所有内容**
复制到**本目录** —— 整目录复制，不用逐个挑文件，不容易漏：

```powershell
# 在解压出来的 release 目录的上一级执行
Copy-Item "release\steamclient_experimental\*" "<本目录>" -Recurse -Force
```

复制完本目录应该是：

```
steamclient_loader_x64.exe
steamclient_loader_x32.exe
steamclient.dll
steamclient64.dll
GameOverlayRenderer.dll
GameOverlayRenderer64.dll
extra_dlls\steamclient_extra_x32.dll
extra_dlls\steamclient_extra_x64.dll
ColdClientLoader.ini                       ← 压缩包自带的原版模板
README.experimental_steamclient.md
dll_injection.EXAMPLE\                     ← Goldberg 的注入示例，用不到
```

> **`ColdClientLoader.ini` 会被压缩包里的原版模板覆盖**（`Exe` 指向
> `steamapps\common\game_folder\game.exe`、`AppId` 为空）。
> **复制完必须跑一次菜单 [5] → [5]（同步游戏目录）** 重新生成，见下一节。
> 不想覆盖可以加 `-Exclude ColdClientLoader.ini`。
>
> 目录里已有 `README.experimental_steamclient.md`，是 Goldberg 自带的说明，可一并参考。

---

## 复制命令（把 GSE 解压目录改成你的实际路径）

```powershell
# 1) 把 GSE_SRC 改成你解压出来的 release 目录（其下有 steamclient_experimental）
$GSE_SRC = "C:\path\to\release\steamclient_experimental"
$DST     = "<工具包目录>\_b\steam_emu\steamclient_mode"

# 2) 整目录复制（含 extra_dlls 子目录）
Copy-Item "$GSE_SRC\*" $DST -Recurse -Force

# 3) 生成配置（自动填你本机的游戏路径，覆盖掉模板里的占位路径）
powershell -NoProfile -ExecutionPolicy Bypass -File "$DST\..\..\..\_kit\kit\steam.ps1" -InitOnly
```

---

## 关于 `ColdClientLoader.ini`

`ColdClientLoader.ini` **不进仓库**（含本机绝对路径）。
目录里放的是 `ColdClientLoader.ini.template`，菜单 [5] 会据此生成真正的 ini，
并把 `Exe` / `ExeRunDir` 自动填成你的游戏路径。

手动生成也可以：

```powershell
$tpl = "$DST\ColdClientLoader.ini.template"
$ini = "$DST\ColdClientLoader.ini"
$game = "E:\SteamLibrary\steamapps\common\MonsterHunterWildsBetatest"
(Get-Content $tpl -Raw) `
    -replace '__GAME_EXE__', "$game\MonsterHunterWilds.exe" `
    -replace '__GAME_DIR__', $game |
  Set-Content $ini -Encoding ASCII
```

---

## 启动游戏

**工作目录必须是本目录**（loader 按相对路径找 dll 和 ini）：

```powershell
$d = "<工具包目录>\_b\steam_emu\steamclient_mode"
Start-Process "$d\steamclient_loader_x64.exe" -WorkingDirectory $d
```

或者直接用菜单 [5] → [2]，它会自动处理工作目录。

---

## 注意事项

- **不要替换**游戏的 `steam_api64.dll`，steamclient 模式下它必须保持原版
- 如果之前装过 regular 模式，先菜单 [5] → [3] 卸载（会恢复原版 DLL）
- 桩要先起好（菜单 [2]），否则游戏会卡在连服务器
