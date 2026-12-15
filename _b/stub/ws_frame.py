#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
最小 WebSocket 帧解析器
用途：在 stub_server 的 proxy_websocket 里做帧级录制，搞清楚
      notify.obt.wilds.monsterhunter.com/ws 上跑的是什么协议。

支持：
  - 单帧 / 分片（continuation）
  - 客户端掩码（MASK=1，服务端回包不掩码）
  - permessage-deflate（RSV1）解压尝试（zlib raw deflate）
  - text(1) / binary(2) / close(8) / ping(9) / pong(10)

不做：extensions 协商、帧校验、错误恢复
"""

import json
import zlib

try:
    import msgpack
except ImportError:
    msgpack = None

OPCODES = {0: "cont", 1: "text", 2: "bin", 8: "close", 9: "ping", 10: "pong"}


class WSParser:
    def __init__(self):
        self.buf = bytearray()
        self.frag = {"opcode": None, "data": bytearray()}

    def feed(self, data):
        """喂入原始字节，返回解析出的完整消息列表。"""
        self.buf.extend(data)
        out = []
        while True:
            fr = self._parse_one()
            if fr is None:
                break
            msg = self._assemble(fr)
            if msg is not None:
                out.append(msg)
        return out

    def _parse_one(self):
        if len(self.buf) < 2:
            return None
        b0 = self.buf[0]
        b1 = self.buf[1]
        fin = (b0 >> 7) & 1
        rsv1 = (b0 >> 6) & 1
        opcode = b0 & 0x0F
        masked = (b1 >> 7) & 1
        ln = b1 & 0x7F
        idx = 2

        if ln == 126:
            if len(self.buf) < 4:
                return None
            ln = int.from_bytes(self.buf[2:4], "big")
            idx = 4
        elif ln == 127:
            if len(self.buf) < 10:
                return None
            ln = int.from_bytes(self.buf[2:10], "big")
            idx = 10

        if ln > 64 * 1024 * 1024:      # 防御：异常长度
            self.buf.clear()
            return None

        mask = None
        if masked:
            if len(self.buf) < idx + 4:
                return None
            mask = bytes(self.buf[idx:idx + 4])
            idx += 4

        if len(self.buf) < idx + ln:
            return None

        payload = bytes(self.buf[idx:idx + ln])
        if mask:
            payload = bytes(payload[i] ^ mask[i % 4] for i in range(len(payload)))
        del self.buf[:idx + ln]

        return {"fin": fin, "rsv1": rsv1, "opcode": opcode, "payload": payload}

    def _assemble(self, fr):
        op = fr["opcode"]
        if op == 0:                      # continuation
            if self.frag["opcode"] is None:
                return None
            self.frag["data"].extend(fr["payload"])
            if fr["fin"]:
                data = bytes(self.frag["data"])
                out = {"opcode": self.frag["opcode"], "data": data, "rsv1": self.frag.get("rsv1", 0)}
                self.frag = {"opcode": None, "data": bytearray()}
                return out
            return None

        if op in (1, 2):
            if not fr["fin"]:
                self.frag = {"opcode": op, "data": bytearray(fr["payload"]), "rsv1": fr["rsv1"]}
                return None
            return {"opcode": op, "data": fr["payload"], "rsv1": fr["rsv1"]}

        return {"opcode": op, "data": fr["payload"], "rsv1": fr["rsv1"]}


def describe(msg, limit=2000):
    """把一帧转成可读字符串：opcode + 长度 + 解码内容。"""
    op = OPCODES.get(msg["opcode"], "?%d" % msg["opcode"])
    data = msg["data"]
    body = None

    if msg.get("rsv1"):
        try:
            data = zlib.decompress(data, -zlib.MAX_WBITS)
            op += "+deflate"
        except Exception:
            body = "<deflate 解压失败>"

    if body is None:
        if msg["opcode"] == 1:
            try:
                body = data.decode("utf-8")
            except Exception:
                body = data[:200].hex()
        elif msg["opcode"] == 2:
            decoded = None
            if msgpack is not None:
                try:
                    obj = msgpack.unpackb(data, raw=False, strict_map_key=False)
                    decoded = json.dumps(obj, ensure_ascii=False, default=str)
                except Exception:
                    decoded = None
            body = decoded if decoded is not None else data[:200].hex()
        elif msg["opcode"] == 8:
            code = int.from_bytes(data[:2], "big") if len(data) >= 2 else 0
            reason = data[2:].decode("utf-8", "replace")
            body = "close code=%d reason=%s" % (code, reason)
        else:
            body = data[:100].hex()

    if len(body) > limit:
        body = body[:limit] + "...(截断)"
    return "%s %dB %s" % (op, len(msg["data"]), body)
