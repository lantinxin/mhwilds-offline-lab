#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
B 阶段本地 TLS 服务桩（443）
- SNI 选择证书（4 个域名各一张）
- HTTP/1.1 请求解析（ALPN 只宣告 http/1.1，检测到 h2 preface 时记录并拒绝）
- 请求全量录制：capture/<host>/<seq>_<METHOD>_<path>.req.bin + .meta.json
- 响应来源优先级：
    1) routes.json 里的显式桩（body 支持 {"__raw_hex": "..."} 或直接 msgpack 结构）
    2) capture 里同 host+method+path 的历史响应（若存在 .resp.bin）
    3) 兜底：200 + msgpack 空 map，并标记 UNMATCHED（写进日志，供下一轮补桩）
- 所有请求/响应都写 logs/stub_YYYYMMDD.log，控制台同步摘要

用法：
  python _b/stub/stub_server.py                 # 监听 0.0.0.0:443
  python _b/stub/stub_server.py --port 8443     # 换端口（测试用）
  python _b/stub/stub_server.py --no-tls        # 明文调试（配合 curl http://）

注意：
  * 443 在 Windows 上不需要管理员，但需要没有别的进程占用。
  * 客户端必须信任 _b/certs/ca/rootCA.crt，否则握手会失败（日志里是 TLS alert）。
"""

import argparse
import asyncio
import datetime
import json
import os
import re
import ssl
import sys
import time
import traceback

try:
    import msgpack
except ImportError:
    print("需要 msgpack: python -m pip install msgpack")
    sys.exit(2)

from ws_frame import WSParser, describe

BASE = os.path.dirname(os.path.abspath(__file__))          # _b/stub
B_DIR = os.path.dirname(BASE)                               # _b
CERTS = os.path.join(B_DIR, "certs")
CAPTURE = os.path.join(B_DIR, "capture")
LOGS = os.path.join(B_DIR, "logs")
ROUTES = os.path.join(BASE, "routes.json")

DOMAINS = [
    "hjm.rebe.capcom.com",
    "mtm.rebe.capcom.com",
    "mtms.rebe.capcom.com",
    "mmr.rebe.capcom.com",
    "nkm.rebe.capcom.com",
    "wlt.rebe.capcom.com",
    "40912.playfabapi.com",
    "obt-api.wilds.monsterhunter.com",
    "api.obt.wilds.monsterhunter.com",
    "notify.obt.wilds.monsterhunter.com",
    "cdn.obt.wilds.monsterhunter.com",
    "selector.gs.capcom.com",
    "obt-ascendance-hunter-profile.s3.ap-northeast-1.amazonaws.com",
]

DEFAULT_BODY = msgpack.packb({}, use_bin_type=True)

# 上游真实服务器（hosts 已经把域名指向 127.0.0.1，所以必须用 IP 直连）
# 用 --upstream-live 时生效：转发 -> 录制 -> 回放
UPSTREAM_IP = {
    # 已验证可用（本次录到 system.json 的节点）
    "hjm.rebe.capcom.com": "13.32.121.101",
    "mtm.rebe.capcom.com": "3.175.227.80",
    "mmr.rebe.capcom.com": "13.225.158.34",
    "nkm.rebe.capcom.com": "18.65.168.98",
    "wlt.rebe.capcom.com": "3.168.245.67",
    "40912.playfabapi.com": "150.171.110.136",
    "api.obt.wilds.monsterhunter.com": "18.172.52.4",
    "notify.obt.wilds.monsterhunter.com": "54.239.163.25",
    "cdn.obt.wilds.monsterhunter.com": "18.65.185.116",
    # DoH 无 A 记录，留空表示不转发（本地桩直接应答）
    "mtms.rebe.capcom.com": "",
    "obt-api.wilds.monsterhunter.com": "",
    "selector.gs.capcom.com": "",
    "obt-ascendance-hunter-profile.s3.ap-northeast-1.amazonaws.com": "",
}

CFG = {
    "upstream_live": False,
    "upstream_timeout": 15.0,
}

STATS = {"req": 0, "hit": 0, "unmatched": 0, "h2": 0, "err": 0}
SEQ = 0
LOG_FH = None
ROUTES_CACHE = {"mtime": 0, "data": {}}
LAST_SNI = {"name": None}   # sni_callback 里记录，供 handle 使用（单连接场景足够）


# ---------------------------------------------------------------------------
# 日志
# ---------------------------------------------------------------------------
def now_str():
    return datetime.datetime.now().strftime("%Y-%m-%d %H:%M:%S.%f")[:-3]


def log(msg):
    global LOG_FH
    line = "[%s] %s" % (now_str(), msg)
    print(line, flush=True)
    try:
        if LOG_FH is not None:
            LOG_FH.write(line + "\n")
            LOG_FH.flush()
    except Exception:
        pass


# ---------------------------------------------------------------------------
# 路由表（热重载）
# ---------------------------------------------------------------------------
def load_routes():
    try:
        m = os.path.getmtime(ROUTES)
    except OSError:
        return ROUTES_CACHE["data"]
    if m != ROUTES_CACHE["mtime"]:
        try:
            with open(ROUTES, "r", encoding="utf-8") as f:
                ROUTES_CACHE["data"] = json.load(f)
            ROUTES_CACHE["mtime"] = m
            log("routes.json 已加载（%d 个 host）" % len(ROUTES_CACHE["data"]))
        except Exception as e:
            log("routes.json 解析失败：%s" % e)
    return ROUTES_CACHE["data"]


def build_body(spec, ctype="application/msgpack"):
    """把 routes.json 里的 body 描述转成字节；json 响应按 JSON 编码。"""
    if isinstance(spec, dict) and "__raw_hex" in spec:
        return bytes.fromhex(spec["__raw_hex"])
    if isinstance(spec, dict) and "__raw_text" in spec:
        return str(spec["__raw_text"]).encode("utf-8")
    if ctype.startswith("application/json") or ctype.startswith("text/"):
        return json.dumps(spec, ensure_ascii=False).encode("utf-8")
    return msgpack.packb(spec, use_bin_type=True)


def _match_in_host(h, method, path, exact_only=False):
    """在单个 host 的路由子树里按「精确路径 → 去查询串 → 通配 *」查找。

    exact_only=True 时只认精确路径/去查询串，不认通配 *。
    """
    if not isinstance(h, dict):
        return None
    keys = (path, path.split("?")[0]) if exact_only else (path, path.split("?")[0], "*")
    for key in keys:
        node = h.get(key)
        if isinstance(node, dict):
            if isinstance(node.get(method), dict):
                return node[method]
            if isinstance(node.get("*"), dict):
                return node["*"]
            if "body" in node or "status" in node:
                return node
    return None


def find_route(host, method, path):
    routes = load_routes()
    h = routes.get(host)

    # 1) 本 host 精确路径（不含通配）。
    #    顺序很重要：通配必须放到最后，否则 127.1.33.7 的 * 规则会把
    #    /systems/... 这类本该回退到 hjm 的请求提前吞掉。
    if isinstance(h, dict):
        hit = _match_in_host(h, method, path, exact_only=True)
        if hit is not None:
            return hit

    # 2) 跨 host 回退：只认精确路径，且在全部 host 中必须唯一命中。
    #    通配 * 规则（hjm 的兜底、S3 桶）不参与回退，否则会抢先返回空响应。
    cands = []
    for other, sub in routes.items():
        if other == host:
            continue
        r = _match_in_host(sub, method, path, exact_only=True)
        if r is not None:
            cands.append((other, r))

    if len(cands) == 1:
        other, r = cands[0]
        log("ROUTE-FALLBACK  host=%s 无匹配，按路径回退到 %s" % (host, other))
        return r

    if len(cands) > 1:
        # 多个 host 都有这条精确路径：选「有更多精确路由」的那个通常更具体，
        # 但为避免发错响应，这里仍然拒绝猜测，只记录。
        log("ROUTE-AMBIGUOUS host=%s path=%s 精确命中 %d 个 host，不猜测：%s"
            % (host, path, len(cands), ", ".join(c[0] for c in cands)))
        return None

    # 3) 最后才回落到本 host 的通配 *。
    #    这一步专门用来吃掉 S3 预签名上传（PUT /hunter-profile/...?X-Amz-...），
    #    客户端连的是 127.1.33.7，所以必须让 127.1.33.7 自己有 * 规则。
    if isinstance(h, dict):
        star = _match_in_host(h, method, path, exact_only=False)
        if star is not None:
            return star
    return None


# ---------------------------------------------------------------------------
# 录制
# ---------------------------------------------------------------------------
def safe_name(s, limit=110):
    s = re.sub(r"[^A-Za-z0-9._-]+", "_", s)
    return s[:limit] or "_"


def record_request(host, method, path, headers, body, extra):
    global SEQ
    SEQ += 1
    d = os.path.join(CAPTURE, safe_name(host, 80))
    os.makedirs(d, exist_ok=True)
    stem = "%04d_%s_%s" % (SEQ, method, safe_name(path))
    base = os.path.join(d, stem)
    try:
        with open(base + ".req.bin", "wb") as f:
            f.write(body)
        meta = {
            "time": now_str(),
            "host": host,
            "method": method,
            "path": path,
            "headers": headers,
            "req_len": len(body),
            "req_msgpack": peek_msgpack(body),
        }
        meta.update(extra or {})
        with open(base + ".meta.json", "w", encoding="utf-8") as f:
            json.dump(meta, f, ensure_ascii=False, indent=2)
    except Exception as e:
        log("录制失败：%s" % e)
    return base


def record_response(base, status, headers, body, matched):
    try:
        with open(base + ".resp.bin", "wb") as f:
            f.write(body)
        with open(base + ".resp.meta.json", "w", encoding="utf-8") as f:
            json.dump({
                "status": status,
                "headers": headers,
                "matched": matched,
                "resp_len": len(body),
                "resp_msgpack": peek_msgpack(body),
            }, f, ensure_ascii=False, indent=2)
    except Exception as e:
        log("响应录制失败：%s" % e)


def peek_msgpack(b, limit=3000):
    """尝试把 msgpack 解成可读 JSON，失败则给十六进制前缀。"""
    if not b:
        return None
    try:
        obj = msgpack.unpackb(b, raw=False, strict_map_key=False)
        s = json.dumps(obj, ensure_ascii=False, default=str)
        return s[:limit]
    except Exception:
        return {"__hex_prefix": b[:64].hex()}


# ---------------------------------------------------------------------------
# HTTP/1.1
# ---------------------------------------------------------------------------
async def read_http1(reader):
    line = await reader.readuntil(b"\r\n")
    request_line = line.decode("latin1").strip()
    if not request_line:
        return None
    parts = request_line.split(" ")
    if len(parts) < 3:
        return None
    method, path, version = parts[0], parts[1], parts[2]

    headers = {}
    while True:
        h = await reader.readuntil(b"\r\n")
        if h in (b"\r\n", b"\n"):
            break
        text = h.decode("latin1").rstrip("\r\n")
        if ":" in text:
            k, v = text.split(":", 1)
            headers[k.strip().lower()] = v.strip()

    body = b""
    cl = headers.get("content-length")
    te = (headers.get("transfer-encoding") or "").lower()
    if te == "chunked":
        chunks = []
        while True:
            size_line = await reader.readuntil(b"\r\n")
            size = int(size_line.strip().split(b";")[0] or b"0", 16)
            if size == 0:
                await reader.readuntil(b"\r\n")
                break
            chunks.append(await reader.readexactly(size))
            await reader.readexactly(2)
        body = b"".join(chunks)
    elif cl:
        try:
            n = int(cl)
        except ValueError:
            n = 0
        if n > 0:
            body = await reader.readexactly(n)
    return method, path, version, headers, body


def http_date():
    """RFC 7231 IMF-fixdate，例：Sun, 14 Dec 2026 02:30:00 GMT"""
    import email.utils
    return email.utils.formatdate(usegmt=True)


def build_http1(status, body, ctype="application/msgpack", close=False):
    reason = {
        200: "OK", 204: "No Content", 400: "Bad Request",
        404: "Not Found", 500: "Internal Server Error", 505: "HTTP Version Not Supported",
    }.get(status, "OK")
    head = (
        "HTTP/1.1 %d %s\r\n"
        "Content-Type: %s\r\n"
        "Content-Length: %d\r\n"
        "Date: %s\r\n"
        "Connection: %s\r\n"
        "Server: MHWilds-Offline-Stub\r\n"
        "\r\n"
    ) % (status, reason, ctype, len(body), http_date(), "close" if close else "keep-alive")
    return head.encode("latin1") + body


# ---------------------------------------------------------------------------
# WebSocket 双向透传
#   notify.obt.wilds.monsterhunter.com/ws 是客户端的事件通道，握手头必须原样
#   送到上游（Connection: Upgrade / Upgrade: websocket / Sec-WebSocket-*），
#   而 forward_upstream 会把这些头丢掉，所以单独走纯 TCP 管道。
# ---------------------------------------------------------------------------
async def proxy_websocket(reader, writer, host, raw_head, initial_body):
    ip = UPSTREAM_IP.get(host, "")
    if not ip:
        log("WS    %-40s 无上游 IP，拒绝握手" % host)
        writer.write(build_http1(502, b"no upstream", "text/plain", close=True))
        await writer.drain()
        return

    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
    ctx.check_hostname = False
    ctx.verify_mode = ssl.CERT_NONE
    try:
        ctx.set_alpn_protocols(["http/1.1"])
    except Exception:
        pass

    try:
        ur, uw = await asyncio.open_connection(ip, 443, ssl=ctx, server_hostname=host)
    except Exception as e:
        log("WS    %-40s 上游连接失败: %s" % (host, e))
        writer.write(build_http1(502, b"upstream fail", "text/plain", close=True))
        await writer.drain()
        return

    log("WS    %-40s -> %s 双向透传开始" % (host, ip))
    try:
        uw.write(raw_head)
        if initial_body:
            uw.write(initial_body)
        await uw.drain()
    except Exception as e:
        log("WS    %-40s 首包发送失败: %s" % (host, e))
        try:
            uw.close()
        except Exception:
            pass
        return

    c2s = WSParser()
    s2c = WSParser()
    wslog_path = os.path.join(LOGS, "ws_%s.log" % time.strftime("%Y%m%d"))
    try:
        wslog = open(wslog_path, "a", encoding="utf-8")
    except Exception:
        wslog = None

    ws_count = {"c2s": 0, "s2c": 0}
    state = {"s2c_head_done": False, "s2c_buf": b""}

    def record(direction, msg):
        ws_count[direction] += 1
        text = describe(msg)
        if wslog is not None:
            try:
                wslog.write("[%s] %s %s  %s\n" % (now_str(), host, direction, text))
                wslog.flush()
            except Exception:
                pass
        if msg["opcode"] in (1, 2):
            log("WSFRAME %-4s %s" % (direction, describe(msg, 500)))

    def feed(direction, chunk):
        """s2c 方向要先剥掉 HTTP 101 响应头，否则会被当成 WS 帧解析。"""
        if direction == "s2c" and not state["s2c_head_done"]:
            buf = state["s2c_buf"] + chunk
            idx = buf.find(b"\r\n\r\n")
            if idx < 0:
                state["s2c_buf"] = buf
                return
            state["s2c_head_done"] = True
            state["s2c_buf"] = b""
            chunk = buf[idx + 4:]
            if not chunk:
                return
        parser = c2s if direction == "c2s" else s2c
        try:
            for m in parser.feed(chunk):
                record(direction, m)
        except Exception:
            pass

    # 客户端握手头已经由 handle 读走了，initial_body 里可能已经带帧
    if initial_body:
        feed("c2s", initial_body)

    async def pump(src, dst, direction):
        try:
            while True:
                d = await src.read(65536)
                if not d:
                    break
                dst.write(d)
                await dst.drain()
                feed(direction, d)
        except Exception:
            pass
        finally:
            try:
                dst.close()
            except Exception:
                pass

    try:
        await asyncio.gather(pump(reader, uw, "c2s"), pump(ur, writer, "s2c"))
    finally:
        if wslog is not None:
            try:
                wslog.close()
            except Exception:
                pass
        log("WS    %-40s 透传结束（上行 %d 帧 / 下行 %d 帧）"
            % (host, ws_count["c2s"], ws_count["s2c"]))


# ---------------------------------------------------------------------------
# 本地 WebSocket 桩（离线模式）
#   离线时没有上游，自己完成握手 + 回 pong + 记录客户端 43 字节状态包。
#   实测客户端发完帧不等业务响应，只需要「握手成功 + 心跳被回应」。
# ---------------------------------------------------------------------------
def ws_build_frame(opcode, payload=b"", fin=True):
    b0 = (0x80 if fin else 0) | (opcode & 0x0F)
    n = len(payload)
    if n < 126:
        hdr = bytes([b0, n])
    elif n < 65536:
        hdr = bytes([b0, 126]) + n.to_bytes(2, "big")
    else:
        hdr = bytes([b0, 127]) + n.to_bytes(8, "big")
    return hdr + payload


def ws_accept_key(key):
    import base64 as _b64
    import hashlib as _hl
    magic = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
    return _b64.b64encode(_hl.sha1((key + magic).encode()).digest()).decode()


async def local_websocket(reader, writer, host, head, rest, headers):
    key = headers.get("sec-websocket-key", "")
    if not key:
        log("WSLOCAL %-34s 缺少 Sec-WebSocket-Key，拒绝" % host)
        writer.write(build_http1(400, b"bad ws handshake", "text/plain", close=True))
        await writer.drain()
        return

    # 记录客户端握手头（排查"握手后立刻断开"用）
    hs = ["--- 客户端握手头 ---"]
    for k, v in headers.items():
        hs.append("    %s: %s" % (k, v))
    log("WSLOCAL %-34s 握手请求:\n%s" % (host, "\n".join(hs)))

    # 客户端要什么扩展就回什么（permessage-deflate 等），否则严格实现会立即断开
    ext = headers.get("sec-websocket-extensions", "")
    proto = headers.get("sec-websocket-protocol", "")

    lines = [
        "HTTP/1.1 101 Switching Protocols",
        "Upgrade: websocket",
        "Connection: Upgrade",
        "Sec-WebSocket-Accept: %s" % ws_accept_key(key),
    ]
    if ext:
        first_ext = ext.split(",")[0].strip()
        lines.append("Sec-WebSocket-Extensions: %s" % first_ext)
        log("WSLOCAL %-34s 回显扩展: %s" % (host, first_ext))
    if proto:
        first_proto = proto.split(",")[0].strip()
        lines.append("Sec-WebSocket-Protocol: %s" % first_proto)
        log("WSLOCAL %-34s 回显子协议: %s" % (host, first_proto))

    # deflate 协商后，客户端帧会带 RSV1，我们用 zlib 解压
    use_deflate = bool(ext) and ("deflate" in ext.lower())
    writer.write(("\r\n".join(lines) + "\r\n\r\n").encode("latin1"))
    await writer.drain()
    log("WSLOCAL %-34s 本地握手完成（离线桩, deflate=%s）" % (host, use_deflate))

    parser = WSParser()
    wslog_path = os.path.join(LOGS, "ws_%s.log" % time.strftime("%Y%m%d"))
    try:
        wslog = open(wslog_path, "a", encoding="utf-8")
    except Exception:
        wslog = None

    counts = {"in": 0, "out": 0}

    def note(direction, msg):
        counts[direction] += 1
        text = describe(msg)
        if wslog is not None:
            try:
                wslog.write("[%s] %s LOCAL %s  %s\n" % (now_str(), host, direction, text))
                wslog.flush()
            except Exception:
                pass
        if msg["opcode"] in (1, 2):
            log("WSLOCAL %-34s %-3s %s" % (host, direction, describe(msg, 400)))

    async def consume(chunk):
        for m in parser.feed(chunk):
            note("in", m)
            op = m["opcode"]
            if op == 9:                       # ping -> pong
                writer.write(ws_build_frame(10, m["data"]))
                await writer.drain()
                note("out", {"opcode": 10, "data": m["data"], "rsv1": 0})
            elif op == 8:                     # close -> 回 close
                writer.write(ws_build_frame(8, m["data"][:2]))
                await writer.drain()
                return False
            else:
                # 业务帧：客户端不等响应，这里只记录
                pass
        return True

    try:
        if rest:
            if not await consume(rest):
                return
        while True:
            d = await reader.read(65536)
            if not d:
                break
            if not await consume(d):
                break
    except Exception:
        pass
    finally:
        if wslog is not None:
            try:
                wslog.close()
            except Exception:
                pass
        try:
            writer.close()
        except Exception:
            pass
        log("WSLOCAL %-34s 结束（收 %d 帧 / 发 %d 帧）"
            % (host, counts["in"], counts["out"]))


# ---------------------------------------------------------------------------
# 上游转发（录制真实响应）
# ---------------------------------------------------------------------------
async def forward_upstream(host, method, path, headers, body):
    """把请求原样转发到真实服务器，返回 (status, headers, body, err)。"""
    ip = UPSTREAM_IP.get(host, "")
    if not ip:
        return None, None, None, "no upstream ip"

    # 客户端头里有些不能带过去（Connection/Host 由我们重写）
    fwd = {}
    for k, v in headers.items():
        if k in ("connection", "host", "accept-encoding"):
            continue
        fwd[k] = v

    req = ["%s %s HTTP/1.1" % (method, path), "Host: " + host]
    for k, v in fwd.items():
        req.append("%s: %s" % (k, v))
    req.append("Connection: close")
    req.append("")
    req.append("")
    raw = "\r\n".join(req).encode("latin1") + body

    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
    ctx.check_hostname = False
    ctx.verify_mode = ssl.CERT_NONE
    try:
        ctx.set_alpn_protocols(["http/1.1"])
    except Exception:
        pass

    try:
        reader, writer = await asyncio.wait_for(
            asyncio.open_connection(ip, 443, ssl=ctx, server_hostname=host),
            timeout=CFG["upstream_timeout"],
        )
    except Exception as e:
        return None, None, None, "connect: %s" % e

    try:
        writer.write(raw)
        await writer.drain()

        head = b""
        while b"\r\n\r\n" not in head:
            chunk = await asyncio.wait_for(reader.read(65536), timeout=CFG["upstream_timeout"])
            if not chunk:
                break
            head += chunk
        if b"\r\n\r\n" not in head:
            return None, None, None, "no response head"

        head_part, _, rest = head.partition(b"\r\n\r\n")
        lines = head_part.split(b"\r\n")
        status_line = lines[0].decode("latin1")
        try:
            status = int(status_line.split(" ")[1])
        except Exception:
            status = 0
        rh = {}
        for line in lines[1:]:
            t = line.decode("latin1")
            if ":" in t:
                k, v = t.split(":", 1)
                rh[k.strip().lower()] = v.strip()

        rbody = rest
        if rh.get("transfer-encoding", "").lower() == "chunked":
            # 简易 chunked 解码
            buf = b""
            data = rbody
            while True:
                if b"\r\n" not in data:
                    more = await asyncio.wait_for(reader.read(65536), timeout=CFG["upstream_timeout"])
                    if not more:
                        break
                    data += more
                    continue
                line, _, data = data.partition(b"\r\n")
                try:
                    size = int(line.strip().split(b";")[0] or b"0", 16)
                except Exception:
                    break
                if size == 0:
                    break
                while len(data) < size + 2:
                    more = await asyncio.wait_for(reader.read(65536), timeout=CFG["upstream_timeout"])
                    if not more:
                        break
                    data += more
                buf += data[:size]
                data = data[size + 2:]
            rbody = buf
        else:
            cl = int(rh.get("content-length", "0") or 0)
            while len(rbody) < cl:
                more = await asyncio.wait_for(reader.read(65536), timeout=CFG["upstream_timeout"])
                if not more:
                    break
                rbody += more
            if cl:
                rbody = rbody[:cl]

        return status, rh, rbody, None
    except Exception as e:
        return None, None, None, "io: %s" % e
    finally:
        try:
            writer.close()
            await writer.wait_closed()
        except Exception:
            pass


# ---------------------------------------------------------------------------
# HTTP/2（ALPN = h2）
#   实测真实 Capcom 服务器在客户端同时提供 h2 与 http/1.1 时优先选 h2，
#   所以客户端可能按 h2 发请求。这里用 h2 库做最小可用的服务端：
#   解析 :method / :path / :authority，复用同一套 routes.json 回放逻辑。
# ---------------------------------------------------------------------------
async def _h2_respond(conn, writer, peer, stream_id, st):
    """对一个已收完请求体的 h2 stream 生成并发送响应。"""
    host = (st["host"] or "").split(":")[0].strip()
    method, path = st["method"], st["path"]

    STATS["req"] += 1
    base = record_request(host, method, path, {}, st["body"],
                          {"peer": str(peer), "alpn": "h2"})

    if CFG["upstream_live"]:
        ustatus, uh, ubody, uerr = await forward_upstream(host, method, path, {}, st["body"])
        if ustatus is not None:
            status = ustatus
            ctype = (uh or {}).get("content-type", "application/msgpack")
            resp = ubody
            matched = "upstream"
            STATS["hit"] += 1
            log("UPSTREAM   %-38s %-6s %s -> %d  %d B" % (host, method, path, status, len(resp)))
        else:
            status = 502
            ctype = "application/json"
            resp = json.dumps({"error": "upstream_unreachable",
                               "detail": str(uerr)}).encode("utf-8")
            matched = "upstream_fail"
            STATS["unmatched"] += 1
    else:
        route = find_route(host, method, path)
        if route is not None:
            status = int(route.get("status", 200))
            ctype = route.get("content_type", "application/msgpack")
            resp = build_body(route.get("body", {}), ctype)
            STATS["hit"] += 1
            matched = "routes"
            log("HIT        %-38s %-6s %s -> %d B" % (host, method, path, len(resp)))
        else:
            status = 200
            ctype = "application/msgpack"
            resp = DEFAULT_BODY
            matched = "default"
            STATS["unmatched"] += 1
            log("UNMATCHED  %-38s %-6s %s  (%d B)"
                % (host, method, path, len(st["body"])))

    record_response(base, status, {"content_type": ctype}, resp, matched)

    headers = [
        (":status", str(status)),
        ("content-type", ctype),
        ("content-length", str(len(resp))),
        ("server", "MHWilds-Offline-Stub"),
    ]
    try:
        conn.send_headers(stream_id, headers, end_stream=(len(resp) == 0))
        if resp:
            conn.send_data(stream_id, resp, end_stream=True)
        writer.write(conn.data_to_send())
        await writer.drain()
    except Exception as e:
        log("HTTP/2  响应发送失败（stream %d）：%s" % (stream_id, e))


async def handle_h2(reader, writer, peer, sni, first):
    """HTTP/2 连接主循环。first 是已读到的首包（含 preface）。"""
    try:
        import h2.config
        import h2.connection
        import h2.events
    except ImportError:
        log("HTTP/2  缺少 h2 库，无法服务 h2 连接：python -m pip install h2")
        return

    cfg = h2.config.H2Configuration(client_side=False, header_encoding="utf-8")
    conn = h2.connection.H2Connection(config=cfg)
    conn.initiate_connection()
    writer.write(conn.data_to_send())
    await writer.drain()
    log("HTTP/2  %-40s 已建立（SNI=%s）" % (str(peer), sni or "-"))

    streams = {}
    try:
        buf = first
        while True:
            if buf:
                try:
                    events = conn.receive_data(buf)
                except Exception as e:
                    log("HTTP/2  %-40s 帧解析失败：%s" % (str(peer), e))
                    break
                buf = b""
                for ev in events:
                    if isinstance(ev, h2.events.RequestReceived):
                        hdrs = dict(ev.headers)
                        streams[ev.stream_id] = {
                            "method": hdrs.get(":method", "GET"),
                            "path": hdrs.get(":path", "/"),
                            "host": hdrs.get(":authority", sni or ""),
                            "body": b"",
                        }
                        log("HTTP/2  %-40s #%d %s %s"
                            % (str(peer), ev.stream_id,
                               hdrs.get(":method", "GET"), hdrs.get(":path", "/")))
                    elif isinstance(ev, h2.events.DataReceived):
                        st = streams.get(ev.stream_id)
                        if st is not None:
                            st["body"] += ev.data
                        try:
                            conn.acknowledge_received_data(ev.flow_controlled_length, ev.stream_id)
                        except Exception:
                            pass
                    elif isinstance(ev, h2.events.StreamEnded):
                        st = streams.pop(ev.stream_id, None)
                        if st is not None:
                            await _h2_respond(conn, writer, peer, ev.stream_id, st)
                    elif isinstance(ev, h2.events.ConnectionTerminated):
                        return
                out = conn.data_to_send()
                if out:
                    writer.write(out)
                    await writer.drain()

            data = await reader.read(65536)
            if not data:
                break
            buf = data
    except (ConnectionResetError, BrokenPipeError, asyncio.IncompleteReadError):
        pass
    except Exception:
        STATS["err"] += 1
        log("HTTP/2  %-40s 异常：\n%s" % (str(peer), traceback.format_exc()))
    finally:
        log("HTTP/2  %-40s 连接结束" % str(peer))
        try:
            writer.close()
            await writer.wait_closed()
        except Exception:
            pass


# ---------------------------------------------------------------------------
# 连接处理
# ---------------------------------------------------------------------------
async def handle(reader, writer):
    peer = writer.get_extra_info("peername")
    sslobj = writer.get_extra_info("ssl_object")
    sni = None
    alpn = None
    tls_ver = None
    if sslobj is not None:
        try:
            sni = LAST_SNI.get("name") or sslobj.server_hostname
            alpn = sslobj.selected_alpn_protocol()
            tls_ver = sslobj.version()
        except Exception:
            pass

    # 记录每一次连接建立：客户端在 TLS 之后立刻断开时，这里就是唯一证据
    # local 是本端实际接收连接的地址 —— 如果是 127.1.33.7 之类，说明有代理在改道
    local = None
    try:
        local = writer.get_extra_info("sockname")
    except Exception:
        pass
    log("CONN  peer=%-24s local=%-22s SNI=%-38s ALPN=%-8s TLS=%s"
        % (str(peer), str(local), sni or "-", alpn or "-", tls_ver or "-"))

    extra = {"peer": str(peer), "sni": sni, "alpn": alpn, "tls": tls_ver}

    try:
        while True:
            try:
                first = await asyncio.wait_for(reader.read(64), timeout=60)
            except asyncio.TimeoutError:
                log("CONN  %-40s 60 秒无数据，关闭" % str(peer))
                break
            if not first:
                log("CONN  %-40s 客户端关闭（未发任何数据）" % str(peer))
                break

            # ---- 诊断：把客户端握手后发来的原始字节记下来 ----
            # 目的：区分「客户端根本没发数据」和「发了但不是完整 HTTP 头」。
            # 前者是证书被拒（pinning）；后者是协议不同（例如二进制的明文预热包）。
            try:
                log("RAW   peer=%s SNI=%s first%d=%r"
                    % (str(peer), sni or "-", len(first), first[:64]))
            except Exception:
                pass
            # ------------------------------------------------

            if first.startswith(b"PRI * HTTP/2.0"):
                STATS["h2"] += 1
                log("HTTP/2 preface (SNI=%s) —— 转入 h2 处理" % (sni or "-"))
                await handle_h2(reader, writer, peer, sni, first)
                return

            # 把已读字节塞回去：重新拼一个 reader 不便，改用缓冲前缀
            prefix = first
            while b"\r\n\r\n" not in prefix:
                try:
                    more = await asyncio.wait_for(reader.read(4096), timeout=10)
                except asyncio.TimeoutError:
                    # 关键诊断：客户端发了数据但 10 秒内凑不出完整 HTTP 头
                    log("RAW   %-40s 头部不完整，10 秒超时。已收 %d 字节: %r"
                        % (str(peer), len(prefix), prefix[:96]))
                    break
                if not more:
                    log("RAW   %-40s 头部不完整，客户端断开。已收 %d 字节: %r"
                        % (str(peer), len(prefix), prefix[:96]))
                    break
                prefix += more
            if b"\r\n\r\n" not in prefix:
                break

            head, _, rest = prefix.partition(b"\r\n\r\n")
            request_line = head.split(b"\r\n", 1)[0].decode("latin1").strip()
            parts = request_line.split(" ")
            if len(parts) < 3:
                break
            method, path, version = parts[0], parts[1], parts[2]

            headers = {}
            for line in head.split(b"\r\n")[1:]:
                text = line.decode("latin1")
                if ":" in text:
                    k, v = text.split(":", 1)
                    headers[k.strip().lower()] = v.strip()

            # body
            # 注意：存档上传（PUT /hunter-profile/...）单次可达 800KB 以上，
            # 必须带超时、且用 list 累积避免 O(n^2) 拷贝，否则会拖住整个连接。
            body = b""
            cl = int(headers.get("content-length", "0") or 0)
            if cl > 0:
                chunks = [rest] if rest else []
                got = len(rest)
                while got < cl:
                    try:
                        more = await asyncio.wait_for(reader.read(min(cl - got, 262144)), timeout=30)
                    except asyncio.TimeoutError:
                        log("BODY  %-40s 读取超时（已收 %d / %d 字节）" % (str(peer), got, cl))
                        break
                    if not more:
                        break
                    chunks.append(more)
                    got += len(more)
                body = b"".join(chunks)[:cl]
                if got >= cl:
                    log("BODY  %-40s %s %s  已收 %d 字节" % (str(peer), method, path[:40], len(body)))
            elif rest:
                body = rest

            host = headers.get("host", sni or (DOMAINS[0] if DOMAINS else "unknown"))
            host = host.split(":")[0].strip()

            # WebSocket：整段头原样透传，不进普通 HTTP 流程
            if (headers.get("upgrade") or "").lower() == "websocket":
                if CFG["upstream_live"]:
                    await proxy_websocket(reader, writer, host, head + b"\r\n\r\n", rest)
                else:
                    await local_websocket(reader, writer, host, head + b"\r\n\r\n", rest, headers)
                return

            STATS["req"] += 1
            base = record_request(host, method, path, headers, body, extra)

            if CFG["upstream_live"]:
                ustatus, uh, ubody, uerr = await forward_upstream(host, method, path, headers, body)
                if ustatus is not None:
                    status = ustatus
                    ctype = (uh or {}).get("content-type", "application/msgpack")
                    resp = ubody
                    matched = "upstream"
                    STATS["hit"] += 1
                    log("UPSTREAM   %-38s %-6s %s -> %d  %d B" % (host, method, path, status, len(resp)))
                else:
                    status = 502
                    ctype = "application/json"
                    resp = json.dumps({"error": "upstream_unreachable", "detail": str(uerr)}).encode("utf-8")
                    matched = "upstream_fail"
                    STATS["unmatched"] += 1
                    log("UPSTREAM_FAIL %-35s %-6s %s : %s" % (host, method, path, uerr))
            else:
                route = find_route(host, method, path)
                if route is not None:
                    status = int(route.get("status", 200))
                    ctype = route.get("content_type", "application/msgpack")
                    resp = build_body(route.get("body", {}), ctype)
                    STATS["hit"] += 1
                    matched = "routes"
                else:
                    status = 200
                    ctype = "application/msgpack"
                    resp = DEFAULT_BODY
                    STATS["unmatched"] += 1
                    matched = "default"
                    log("UNMATCHED  %-38s %-6s %s  (%d B)" % (host, method, path, len(body)))

            record_response(base, status, {"content_type": ctype}, resp, matched)

            if matched == "routes":
                log("HIT        %-38s %-6s %s -> %d B" % (host, method, path, len(resp)))
            writer.write(build_http1(status, resp, ctype))
            await writer.drain()

            if (headers.get("connection") or "").lower() == "close":
                break

    except (ConnectionResetError, BrokenPipeError, asyncio.IncompleteReadError):
        pass
    except Exception:
        STATS["err"] += 1
        log("连接处理异常：\n" + traceback.format_exc())
    finally:
        try:
            writer.close()
            await writer.wait_closed()
        except Exception:
            pass


# ---------------------------------------------------------------------------
# TLS 上下文
# ---------------------------------------------------------------------------
def make_context(outdir):
    ctxs = {}
    for d in DOMAINS:
        crt = os.path.join(CERTS, "leaf", d + ".crt")
        key = os.path.join(CERTS, "leaf", d + ".key")
        if not (os.path.exists(crt) and os.path.exists(key)):
            log("缺少证书：%s" % crt)
            continue
        c = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        c.load_cert_chain(crt, key)
        # 真实 Capcom 服务器优先协商 h2（实测 offer=h2,http/1.1 -> selected=h2）。
        # 只宣告 http/1.1 时，要求 h2 的客户端可能在握手后立刻中止、不发请求。
        # 这里同时宣告两者，兼容两种情况。
        c.set_alpn_protocols(["h2", "http/1.1"])
        c.minimum_version = ssl.TLSVersion.TLSv1_2
        ctxs[d] = c

    # 额外：一张给 127.0.0.1 / localhost 自测用（第一张证书已含这两个 SAN）
    if ctxs:
        first = ctxs[DOMAINS[0]]
        ctxs["127.0.0.1"] = first
        ctxs["localhost"] = first

    # 无 SNI 连接的兜底证书。
    # 之前用 DOMAINS[0]（hjm）当 default，但游戏会连 127.1.33.7 这类回环地址
    # 且不带 SNI —— 客户端按 IP 校验证书时，hjm 那张没有对应 IP SAN，
    # 校验失败就直接断开、连 HTTP 请求都不发。所以这里换用专门签发的
    # _default 证书（含 127.1.33.7 / 127.0.0.1 等 IP SAN + 全部域名）。
    fallback = ctxs.get(DOMAINS[0])
    dcrt = os.path.join(CERTS, "leaf", "_default.crt")
    dkey = os.path.join(CERTS, "leaf", "_default.key")
    if os.path.exists(dcrt) and os.path.exists(dkey):
        c = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        c.load_cert_chain(dcrt, dkey)
        c.set_alpn_protocols(["h2", "http/1.1"])
        c.minimum_version = ssl.TLSVersion.TLSv1_2
        fallback = c
        log("无 SNI 兜底证书：_default（含回环 IP SAN）")
    else:
        log("未找到 _default 证书，无 SNI 连接将回落 %s（可能被客户端拒绝）" % DOMAINS[0])

    default = fallback
    if default is None:
        return None, None

    def sni_cb(sslsock, server_name, ctx):
        LAST_SNI["name"] = server_name
        if server_name and server_name in ctxs:
            sslsock.context = ctxs[server_name]
        return None

    default.sni_callback = sni_cb
    return default, ctxs


async def stats_loop():
    while True:
        await asyncio.sleep(30)
        log("STATS  请求 %d | 命中 %d | 未命中 %d | h2 %d | 错误 %d"
            % (STATS["req"], STATS["hit"], STATS["unmatched"], STATS["h2"], STATS["err"]))


async def amain(args):
    global LOG_FH
    os.makedirs(CAPTURE, exist_ok=True)
    os.makedirs(LOGS, exist_ok=True)
    LOG_FH = open(os.path.join(LOGS, "stub_%s.log" % time.strftime("%Y%m%d")), "a", encoding="utf-8")

    log("=" * 70)
    log("MHWilds Beta 离线服务桩启动")
    log("  bind      : %s:%d" % (args.host, args.port))
    log("  capture   : %s" % CAPTURE)
    log("  routes    : %s" % ROUTES)
    log("  tls       : %s" % ("off" if args.no_tls else "on (ALPN=h2,http/1.1)"))
    log("=" * 70)

    ctx = None
    if not args.no_tls:
        ctx, ctxs = make_context(CAPTURE)
        if ctx is None:
            log("没有可用证书，退出。先跑 python _b/certs/make_certs.py")
            return 2
        log("已加载证书 %d 张：%s" % (len(ctxs), ", ".join(sorted(ctxs.keys()))))

    server = await asyncio.start_server(handle, args.host, args.port, ssl=ctx)
    asyncio.create_task(stats_loop())

    addrs = ", ".join(str(s.getsockname()) for s in server.sockets)
    log("listening on %s" % addrs)

    async with server:
        await server.serve_forever()
    return 0


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--host", default="0.0.0.0")
    ap.add_argument("--port", type=int, default=443)
    ap.add_argument("--no-tls", action="store_true")
    ap.add_argument("--upstream-live", action="store_true",
                    help="转发到真实服务器并录制响应（趁 OBT 未关服时用）")
    args = ap.parse_args()
    CFG["upstream_live"] = args.upstream_live
    try:
        return asyncio.run(amain(args))
    except KeyboardInterrupt:
        log("收到 Ctrl-C，退出")
        return 0


if __name__ == "__main__":
    sys.exit(main())
