#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
刷新 routes.json 里所有 JWT 的有效期
- 保留 header / signature 原样（客户端没有 Capcom 公钥，通常只解析 payload）
- 只改 payload 的 iat / exp，推到未来 N 天
- 同时处理 rebe_token 与 gcp_token 之外的其他 JWT 字符串字段

用法：
  python _b/tools/refresh_tokens.py            # 默认 3650 天
  python _b/tools/refresh_tokens.py --days 30
  python _b/tools/refresh_tokens.py --dry-run
"""

import argparse
import base64
import json
import os
import sys
import time

BASE = os.path.dirname(os.path.abspath(__file__))
B_DIR = os.path.dirname(BASE)
ROUTES = os.path.join(B_DIR, "stub", "routes.json")


def b64d(s):
    return base64.urlsafe_b64decode(s + "=" * (-len(s) % 4))


def b64e(b):
    return base64.urlsafe_b64encode(b).decode().rstrip("=")


def is_jwt(s):
    return isinstance(s, str) and s.count(".") == 2 and s.startswith("eyJ")


def refresh_jwt(tok, days):
    h, p, s = tok.split(".")
    try:
        payload = json.loads(b64d(p))
    except Exception:
        return tok, None
    now = int(time.time())
    old_exp = payload.get("exp")
    payload["iat"] = now
    payload["exp"] = now + days * 86400
    newp = b64e(json.dumps(payload, separators=(",", ":"), ensure_ascii=False).encode())
    return "%s.%s.%s" % (h, newp, s), old_exp


def walk(obj, days, stats, dry):
    """递归找 JWT 字符串并刷新。"""
    if isinstance(obj, dict):
        for k in list(obj.keys()):
            v = obj[k]
            if is_jwt(v):
                new, old_exp = refresh_jwt(v, days)
                if old_exp is not None:
                    stats.append((k, old_exp, days))
                    if not dry:
                        obj[k] = new
            elif isinstance(v, (dict, list)):
                walk(v, days, stats, dry)
    elif isinstance(obj, list):
        for i, v in enumerate(obj):
            if is_jwt(v):
                new, old_exp = refresh_jwt(v, days)
                if old_exp is not None:
                    stats.append(("[%d]" % i, old_exp, days))
                    if not dry:
                        obj[i] = new
            elif isinstance(v, (dict, list)):
                walk(v, days, stats, dry)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--days", type=int, default=3650)
    ap.add_argument("--dry-run", action="store_true")
    args = ap.parse_args()

    if not os.path.exists(ROUTES):
        print("找不到 routes.json:", ROUTES)
        return 2

    with open(ROUTES, encoding="utf-8") as f:
        routes = json.load(f)

    total = 0
    for host, paths in routes.items():
        for path, methods in paths.items():
            for method, spec in methods.items():
                body = spec.get("body") if isinstance(spec, dict) else None
                if not isinstance(body, dict) or "__raw_hex" not in body:
                    continue
                try:
                    raw = bytes.fromhex(body["__raw_hex"])
                except Exception:
                    continue
                try:
                    obj = json.loads(raw.decode("utf-8"))
                except Exception:
                    continue

                stats = []
                walk(obj, args.days, stats, args.dry_run)
                if stats:
                    total += len(stats)
                    for key, old_exp, days in stats:
                        old_t = time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(old_exp)) if old_exp else "?"
                        print("  %-42s %-30s %-16s -> +%d 天" % (host, path, old_t, days))
                    if not args.dry_run:
                        body["__raw_hex"] = json.dumps(obj, ensure_ascii=False).encode("utf-8").hex()
                        spec["content_type"] = "application/json"

    if args.dry_run:
        print("\n[dry-run] 共 %d 个 JWT，未写回" % total)
        return 0

    if total:
        with open(ROUTES, "w", encoding="utf-8") as f:
            json.dump(routes, f, ensure_ascii=False, indent=1)
        print("\n已刷新 %d 个 JWT，写回 routes.json" % total)
    else:
        print("routes.json 里没有需要刷新的 JWT")
    return 0


if __name__ == "__main__":
    sys.exit(main())
