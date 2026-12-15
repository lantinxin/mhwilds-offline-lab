#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
服务桩本地自测（不需要游戏）
- 用生成的 CA 校验证书链
- 验证 4 个域名的 SNI 各自拿到对应证书
- 发一个 msgpack POST，确认能收到 200 + application/msgpack
- 确认 capture/ 下生成了录制文件

前提：服务已在 443 监听（python _b/stub/stub_server.py）
用法：python _b/selftest.py [--host 127.0.0.2] [--port 443]
"""

import argparse
import json
import os
import socket
import ssl
import sys

import msgpack

BASE = os.path.dirname(os.path.abspath(__file__))
CA = os.path.join(BASE, "certs", "ca", "rootCA.crt")
CAPTURE = os.path.join(BASE, "capture")

DOMAINS = [
    "hjm.rebe.capcom.com",
    "mtm.rebe.capcom.com",
    "40912.playfabapi.com",
    "obt-api.wilds.monsterhunter.com",
]


def make_ctx():
    ctx = ssl.create_default_context(cafile=CA)
    ctx.check_hostname = True
    ctx.verify_mode = ssl.CERT_REQUIRED
    return ctx


def one_request(domain, host, port, path, payload):
    ctx = make_ctx()
    body = msgpack.packb(payload, use_bin_type=True)
    req = (
        "POST %s HTTP/1.1\r\n"
        "Host: %s\r\n"
        "Content-Type: application/msgpack\r\n"
        "Content-Length: %d\r\n"
        "Connection: close\r\n"
        "\r\n"
    ) % (path, domain, len(body))
    with socket.create_connection((host, port), timeout=8) as raw:
        with ctx.wrap_socket(raw, server_hostname=domain) as s:
            cert = s.getpeercert()
            cn = None
            for rdn in cert.get("subject", ()):
                for k, v in rdn:
                    if k == "commonName":
                        cn = v
            s.sendall(req.encode("latin1") + body)
            data = b""
            while True:
                chunk = s.recv(65536)
                if not chunk:
                    break
                data += chunk
    head, _, resp_body = data.partition(b"\r\n\r\n")
    status_line = head.split(b"\r\n")[0].decode("latin1")
    headers = {}
    for line in head.split(b"\r\n")[1:]:
        if b":" in line:
            k, v = line.split(b":", 1)
            headers[k.strip().decode("latin1").lower()] = v.strip().decode("latin1")
    return cert, cn, status_line, headers, resp_body


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--host", default="127.0.0.2",
                    help="桩的监听地址（默认 127.0.0.2，避开 127.0.0.1 上的其它本地服务）")
    ap.add_argument("--port", type=int, default=443)
    args = ap.parse_args()

    if not os.path.exists(CA):
        print("缺少 CA：%s\n先跑 python _b/certs/make_certs.py" % CA)
        return 2

    print("=" * 74)
    print("SNI / 证书链 / msgpack 自测  (%s:%d)" % (args.host, args.port))
    print("=" * 74)

    ok = True
    for d in DOMAINS:
        try:
            cert, cn, status, headers, body = one_request(
                d, args.host, args.port, "/__selftest__", {"probe": d, "n": 1}
            )
        except ssl.SSLCertVerificationError as e:
            print("  [FAIL] %-40s 证书校验失败：%s" % (d, e))
            ok = False
            continue
        except Exception as e:
            print("  [FAIL] %-40s 连接失败：%s" % (d, e))
            ok = False
            continue

        ctype = headers.get("content-type", "")
        good = cn == d and "200" in status and ctype == "application/msgpack"
        print("  [%s] %-40s CN=%-40s %s  %s  %dB" % (
            "OK" if good else "??", d, cn, status, ctype, len(body)))
        if not good:
            ok = False

    print()
    print("录制目录：")
    if os.path.isdir(CAPTURE):
        total = 0
        for root, dirs, files in os.walk(CAPTURE):
            n = len([f for f in files if f.endswith(".meta.json") and not f.endswith(".resp.meta.json")])
            if n:
                print("  %-58s %d 条" % (root.replace(CAPTURE, "capture"), n))
                total += n
        print("  合计 %d 条" % total)
        if total == 0:
            print("  !! 没有生成录制文件，检查服务日志")
            ok = False
    else:
        print("  !! capture 目录不存在")
        ok = False

    print()
    print("RESULT:", "PASS" if ok else "FAIL")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
