# B 阶段：本地 TLS 服务桩（离线服务复现）

> ⚠️ **本文档大部分内容停留在早期阶段，多处已过时**。
> 当前实际状态请看项目根的 `README.md` 与 `交接文档-第三阶段.md`。
>
> 已知过时项（逐条对应下文）：
> - 第 1 节：证书实际是 **13 张域名证书 + 1 张 `_default`**，不是 4 张
> - 第 2.2 节：hosts 域名是 **15 个**，且示例域名应为 `api.obt.wilds.monsterhunter.com`
> - 第 5 节：`routes.json` **不是可靠的热重载**，改完建议重启桩
> - 第 6 节：HTTP/2 **已支持**（ALPN h2），不再是待办
> - 第 6 节：「证书 pinning」结论**已被推翻**，真实原因是证书 SAN 缺 IP
> - 第 8 节：CA SHA1 应为 `4B67A474A051BC4967AF941F08AA8D15852AE2F7`

目标：在不连官方服务器的前提下，让客户端拿到"看起来正常"的 msgpack 响应，
从而越过登录 / 会话 / 任务可用性等判定。与 A 阶段的区别：A 改内存，B 改网络。

---

## 1. 目录结构

```
D:\工程\Wild Mods\离线Beta\_b\
├─ certs\
│  ├─ make_certs.py                 CA + 4 张服务器证书生成器（已跑过）
│  ├─ ca\rootCA.crt                 根证书（装进 CurrentUser\Root 用这个）
│  ├─ ca\rootCA.key                 根私钥
│  ├─ leaf\<domain>.crt / .key      服务器证书（SAN 含真实域名）
│  └─ leaf\_summary.txt             指纹与有效期汇总
├─ stub\
│  ├─ stub_server.py                TLS 443 服务桩（录制 + 回放）
│  ├─ routes.json                   实际生效的桩表（默认空 = 纯录制）
│  └─ routes.example.json           桩表格式说明 + PlayFab 登录示例
├─ capture\                         录制产物（按 host 分目录）
├─ logs\                            stub_YYYYMMDD.log / server.out / server.err
├─ tools\
│  ├─ install_hosts.ps1             写入 hosts 重定向块（需管理员）
│  ├─ uninstall_hosts.ps1           移除重定向块（需管理员）
│  ├─ install_ca.ps1                安装根证书（需管理员）
│  └─ uninstall_ca.ps1              卸载根证书（需管理员）
├─ run_server.ps1                   启动服务桩
└─ selftest.py                      本地自测（不启动游戏）
```

---

## 2. 启用（三步，缺一不可）

### 2.1 安装根证书（管理员 PowerShell）

```powershell
powershell -ExecutionPolicy Bypass -File "D:\工程\Wild Mods\离线Beta\_b\tools\install_ca.ps1"
```

等价命令：

```
certutil -addstore -user Root "D:\工程\Wild Mods\离线Beta\_b\certs\ca\rootCA.crt"
```

> 装到 **CurrentUser\Root**。游戏若走 Windows 证书链（schannel/WinHTTP），这样就够。
> 若游戏内置 CA bundle（libcurl 自编译），系统存储无效，需要在客户端侧绕过校验——见第 6 节。

### 2.2 写入 hosts 重定向（管理员 PowerShell）

```powershell
powershell -ExecutionPolicy Bypass -File "D:\工程\Wild Mods\离线Beta\_b\tools\install_hosts.ps1"
```

会追加一个带标记的块，并把原文件备份成 `_b\tools\hosts.bak_offline`：

```
# === MHWilds offline stub begin ===
127.0.0.1   hjm.rebe.capcom.com
127.0.0.1   mtm.rebe.capcom.com
127.0.0.1   40912.playfabapi.com
127.0.0.1   obt-api.wilds.monsterhunter.com
# === MHWilds offline stub end ===
```

### 2.3 启动服务桩

```powershell
powershell -ExecutionPolicy Bypass -File "D:\工程\Wild Mods\离线Beta\_b\run_server.ps1"
```

或直接：

```
python D:\工程\Wild Mods\离线Beta\_b\stub\stub_server.py --port 443
```

看到 `listening on ('0.0.0.0', 443)` 即成功。

---

## 3. 自测（不启动游戏）

```
python D:\工程\Wild Mods\离线Beta\_b\selftest.py --port 443
```

期望输出：

```
[OK] hjm.rebe.capcom.com                      CN=hjm.rebe.capcom.com       HTTP/1.1 200 OK  application/msgpack
[OK] mtm.rebe.capcom.com                      CN=mtm.rebe.capcom.com       HTTP/1.1 200 OK  application/msgpack
[OK] 40912.playfabapi.com                     CN=40912.playfabapi.com      HTTP/1.1 200 OK  application/msgpack
[OK] obt-api.wilds.monsterhunter.com          CN=obt-api.wilds.monsterhunter.com  HTTP/1.1 200 OK  application/msgpack
RESULT: PASS
```

它同时验证：证书链、SNI 分证书、msgpack 往返、录制落盘。

---

## 4. 抓真实请求（第一次跑游戏）

1. 先确保 **A 阶段的拦截全部取消**（`Offline Guard` → `取消全部拦截`），否则观察不到真实行为。
2. 启动游戏，进标题。
3. 观察 `_b\logs\stub_YYYYMMDD.log` 与 `_b\capture\`：

| 现象 | 含义 | 下一步 |
|---|---|---|
| 出现 `POST /xxx  UNMATCHED` + capture 里生成文件 | 抓到了，链路通 | 看第 5 节补桩 |
| 日志里是 TLS alert / 握手失败 | 客户端不信任我们的 CA | 第 6 节 |
| 完全没有连接记录 | 客户端没走 hosts（硬编码 IP / DoH / 代理） | 第 6 节 |
| `HTTP/2 preface ... 505` | 客户端强制 h2 | 第 6 节 |

---

## 5. 补桩流程

每个请求都会落两个文件：

```
capture/<host>/0007_POST_Client_LoginWithCustomID.req.bin     原始请求体
capture/<host>/0007_POST_Client_LoginWithCustomID.meta.json   头 + 可读化 msgpack
capture/<host>/0007_POST_Client_LoginWithCustomID.resp.bin    实际返回
capture/<host>/0007_POST_Client_LoginWithCustomID.resp.meta.json
```

从 `.meta.json` 里 `req_msgpack` 字段能直接看到客户端发了什么（已转成 JSON）。

然后在 `stub/routes.json` 里加：

```json
{
  "40912.playfabapi.com": {
    "/Client/LoginWithCustomID": {
      "POST": {
        "status": 200,
        "body": {
          "code": 200,
          "status": "OK",
          "data": {
            "SessionTicket": "OFFLINE-STUB-TICKET",
            "PlayFabId": "OFFLINE0001"
          }
        }
      }
    }
  }
}
```

`routes.json` 是热重载的，但**实测不可靠**，改完建议重启桩（见 `交接文档-第三阶段.md` 第九节）。

`body` 三种写法：

- 直接写结构 → 被 msgpack 打包
- `{"__raw_hex": "82a4..."}` → 原样返回字节（用于必须逐字节一致的场景）
- `{"__raw_text": "..."}` → 原样返回 UTF-8 文本

匹配顺序：精确 path → 去查询串的 path → `*`；method 同理。

---

## 6. 已知限制与对应处理

| 限制 | 判断依据 | 处理 |
|---|---|---|
| **客户端强制 HTTP/2** | 日志出现 `HTTP/2 preface ... 505` | 需要 h2 桩（`h2` 库已装，扩展 `stub_server.py` 的 ALPN 与帧处理） |
| **客户端用 HTTP/3/QUIC** | 完全没有 TCP 连接 | hosts 对 UDP 无效，需要 UDP 桩或防火墙拦截后降级 |
| ~~**证书 pinning**~~ | **该结论已被推翻**，真实原因是 `_default` 证书 SAN 缺 `127.1.33.7`。详见 `交接文档-第三阶段.md` 第二节 | 补 IP SAN 即可，无需 hook |
| **硬编码 IP / DoH** | hosts 生效但无连接 | 需要防火墙把目标 IP 重定向（netsh interface portproxy 或 WinDivert） |
| **客户端不认系统 CA** | 握手失败但 hosts 正确 | 同上，pinng/内置 bundle |

---

## 7. 回滚

```powershell
# 1) 停服务：在跑服务的窗口按 Ctrl-C，或
Get-NetTCPConnection -LocalPort 443 -State Listen | ForEach-Object { Stop-Process -Id $_.OwningProcess -Force }

# 2) 移除 hosts（管理员）
powershell -ExecutionPolicy Bypass -File "D:\工程\Wild Mods\离线Beta\_b\tools\uninstall_hosts.ps1"

# 3) 卸载 CA（管理员）
powershell -ExecutionPolicy Bypass -File "D:\工程\Wild Mods\离线Beta\_b\tools\uninstall_ca.ps1"
```

`capture\` 和 `logs\` 可以直接删，不影响系统。

---

## 8. 本阶段已完成的验证

- CA 与 4 张服务器证书生成完成（CA SHA1 `69003F161701229F3C253F8B5D3EA3D51E60AAC3`，叶子有效期至 2029-03-17）
- 服务桩在 443 正常监听，SNI 按域名分发证书（4/4 证书 CN 与请求域名一致）
- 证书链用生成的 CA 校验通过（`ssl.CERT_REQUIRED` + `check_hostname`）
- msgpack 请求体解码、响应打包、Content-Type 正确
- 录制落盘：`capture/<host>/<seq>_<METHOD>_<path>.{req.bin,meta.json,resp.bin,resp.meta.json}`
- 自测 `RESULT: PASS`
