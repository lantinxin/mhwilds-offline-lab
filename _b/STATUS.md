# B 阶段进度快照（2026-12-14 02:10）

> ⚠️ **历史快照，勿据此操作**。本文档记录的是 2026-12-14 的状态，
> 其中「23 条路由」「WS 只做透传」「JWT 今天过期」等均已过时。
> 当前实际状态请看项目根的 `交接文档-第三阶段.md` 与 `README.md`。
>
> 主要过时项：
> - 路由数：本文写 23 条 → 实际 57 条精确路径
> - 桩绑定：本文隐含 `127.0.0.1` → 实际 `0.0.0.0 443`
> - WebSocket：本文写「只做透传」 → 实际有本地 WS 桩 + 帧记录
> - 单人流程：本文写「差最后一步验证」 → 实际已完整跑通

## 一句话状态

**在线转发模式已完整打通**（登录 → 大厅 → 建房间 → 进任务 → 结算），
**离线回放桩已备好**（23 条路由、27 KB），差最后一步验证。

## 已验证通过的完整链路

```
hjm  GET  /systems/EAR-BX-WW/00010000/system.json          200   893 B
hjm  GET  /systems/EAR-P-WW/10430000/system.json           200   884 B
mtm  POST /v1/steam-steam/sign/EAR-BX-WW                   200  1969 B
mtm  GET  /v1/consent/documents/EAR-BX-WW/CN/zh-hans/over   200   267 B
mtm  GET  /v1/token/refresh/                               200   900 B
pfx  POST /MultiplayerServer/ListPartyQosServers            200  1431 B
api  POST /auth/login                                      200   290 B
api  POST /auth/ticket                                     200    46 B
api  POST /delivery_data/get                               200  3735 B
api  POST /delivery_data/get_login_bonus                   200    96 B
api  POST /hunter/sync                                     200   201 B
api  POST /hunter/profile/update                           200  1950 B
api  POST /obt/play                                        200     1 B
api  POST /quest/log/send                                  200     1 B
nof  GET  /ws                                    WebSocket 双向透传成功
```

## 关键发现：OBT 有效期在服务器 JSON 里

`system.json` → `custom_property`（base64）解码后：

```json
{ "is_review": false,
  "obt_info": { "env": 1, "start_time": 1796963400, "end_time": 1797310800 },
  "url": { "api": "https://api.obt.wilds.monsterhunter.com",
           "notify": "wss://notify.obt.wilds.monsterhunter.com",
           "cdn": "https://cdn.obt.wilds.monsterhunter.com" },
  "web": 6 }
```

- 原始窗口：2026-12-11 13:30 → 2026-12-15 14:00
- 已生成补丁版：`end_time = 2524608000`（2050-01-01）
- 位置：`_b/capture/real/system_patched.json`，已并入 `routes.json`

## 产物清单

```
_b\certs\ca\rootCA.crt                根证书（已装进 CurrentUser\Root，SHA1 69003F16…）
_b\certs\leaf\*.crt                   12 张域名证书
_b\capture\real\system.json           真实 system.json 原件
_b\capture\real\system_patched.json   OBT 延到 2050 的补丁版
_b\stub\routes.json                   离线回放桩（23 条路由）
_b\stub\stub_server.py                TLS 443 桩（--upstream-live / 纯本地两模式）
_b\tools\switch_mode.ps1              安全切换（游戏在跑时拒绝切换）
_b\tools\install_hosts.ps1            hosts 重定向（12 域名）
_b\tools\install_ca.ps1               装 CA
_b\logs\stub_20261214.log             全部请求日志
capture 共计                          65 条请求
```

## 早上 8 点继续的步骤

```powershell
# 1) 确认桩在跑（电脑重启后需要重新启动）
powershell -ExecutionPolicy Bypass -File "D:\工程\Wild Mods\离线Beta\_b\tools\switch_mode.ps1" status

# 2) 若未运行，先起在线模式
powershell -ExecutionPolicy Bypass -File "D:\工程\Wild Mods\离线Beta\_b\tools\switch_mode.ps1" online

# 3) 启动游戏，确认能进大厅（GPU 已钉死 4060，见 UserGpuPreferences）
```

**核心验证（关服前必须做完）**：

```powershell
# 4) 退出游戏 → 切离线模式
powershell -ExecutionPolicy Bypass -File "D:\工程\Wild Mods\离线Beta\_b\tools\switch_mode.ps1" offline

# 5) 启动游戏，看能否进大厅 + 建房间
#    日志应有 "HIT" 而不是 "UPSTREAM"
Get-Content "D:\工程\Wild Mods\离线Beta\_b\logs\server.out" -Tail 30
```

## 已知缺口

| 项 | 状态 | 影响 |
|---|---|---|
| HTTP 全部接口 | ✅ 已录可回放 | 无 |
| WebSocket `/ws` | ⚠️ 只做了透传，没录帧内容 | 离线时房间/通知可能卡住，需要本地 WS 桩 |
| `rebe_token` JWT | ⚠️ `exp=1797194966`（今天 05:49 过期） | 过期后离线回放可能被客户端拒绝，需要重新签发或改 exp |
| 结算请求 | ✅ 无专用 HTTP 请求，走 `/hunter/profile/update` + WS | 无 |

## 回滚

```powershell
powershell -ExecutionPolicy Bypass -File "_b\tools\uninstall_hosts.ps1"
powershell -ExecutionPolicy Bypass -File "_b\tools\uninstall_ca.ps1"
Get-NetTCPConnection -LocalPort 443 -State Listen | ForEach-Object { Stop-Process -Id $_.OwningProcess -Force }
```

## 注意

- **不要在游戏运行时切换桩模式**，会掐断连接池报 `S9052-TAD-W79J`（`switch_mode.ps1` 已加保护）
- GPU 偏好已写入 `HKCU\Software\Microsoft\DirectX\UserGpuPreferences`，若再出现 `Unsupported graphics card`，先用任务管理器结束 GameViewer 的 4 个进程再试
- OBT 官方关服时间：**2026-12-15 14:00**

---

# 09:06 更新：两个缺口的前置准备

## 已完成

### 1. WebSocket 帧级录制（代码就绪，待游戏验证）

新增 `_b/stub/ws_frame.py`：最小 WS 帧解析器
- 支持分片（continuation）、客户端掩码、permessage-deflate 解压
- 识别 text(1) / binary(2) / close(8) / ping(9) / pong(10)
- binary 帧自动尝试 msgpack 解码成 JSON

`stub_server.py` 的 `proxy_websocket()` 已接入：
- 上行/下行逐帧解析
- 完整帧内容写入 `_b/logs/ws_YYYYMMDD.log`
- 数据帧同时打控制台 `WSFRAME c2s/s2c ...`
- 连接结束时报告「上行 N 帧 / 下行 N 帧」

这样能回答一个关键问题：**房间创建和结算到底走不走 WebSocket**。

### 2. JWT 有效期刷新（已完成）

新增 `_b/tools/refresh_tokens.py`：
- 递归扫描 `routes.json` 所有响应体里的 JWT
- 只改 payload 的 `iat` / `exp`，header 与 signature 原样保留
- 客户端没有 Capcom 公钥，正常只解析 payload、不验签

实测结果：

```
/v1/steam-steam/sign/EAR-BX-WW  rebe_token  exp=2036-12-11 有效
/v1/token/refresh/              rebe_token  exp=2036-12-11 有效
    aud=2f54e0a0-1c34-40e5-99fd-0cc75fba7320  app=EAR-BX-WW  sid=76561199641041832
system.json obt_info: start=1700000000  end=2524608000  ->  2050-01-01
```

## 当前可验证清单

启动游戏后应看到：

1. `_b/logs/server.out` 里 `UPSTREAM ... 200`（HTTP 正常转发）
2. `_b/logs/ws_20261214.log` 出现帧记录，形如：
   ```
   [time] notify.obt.wilds.monsterhunter.com c2s bin 42B {"type":"...","body":{...}}
   [time] notify.obt.wilds.monsterhunter.com s2c text 18B {"type":"ping"}
   ```
3. 连接结束时 `WS ... 透传结束（上行 N 帧 / 下行 M 帧）`

如果 ws 日志里出现 `"type":"create_room"` 之类，说明房间走 WS，离线时必须做本地 WS 桩。

## 下一步（按优先级）

| 优先级 | 事项 | 触发条件 |
|---|---|---|
| P0 | 切 offline 验证整条链路 | WS 帧录到之后 |
| P1 | 本地 WS 桩（若房间走 WS） | ws 日志确认后 |
| P2 | JWT 若仍被拒（客户端验签） | offline 启动报 token 错时 |

## 命令备忘

```powershell
# 重启令牌刷新（每次重建 routes.json 后跑一次）
python _b\tools\refresh_tokens.py

# 安全切换
powershell -ExecutionPolicy Bypass -File _b\tools\switch_mode.ps1 status
powershell -ExecutionPolicy Bypass -File _b\tools\switch_mode.ps1 online|offline
```
