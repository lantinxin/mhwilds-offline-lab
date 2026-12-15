#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
时间窗口安全化：把 routes.json 里所有"有效期窗口"类时间字段改成长期有效。

为什么需要：
  OBT 客户端会拿服务器下发的时间戳跟本地时钟比较。关服后这些窗口全部过期
  （banner、限时任务、赛季事件、OBT 本体），不同时区还可能额外偏差几小时。
  把所有窗口统一拉成 2023-11 ~ 2050-01，就与时区无关了。

只改"窗口"字段，不动"时长/耗时"字段：
  改  : StartTime / EndTime / OpenTime / CloseTime / Expire* / expired_at
            / begin_time / end_time / start_time / PeriodStart / PeriodEnd
  不动: elapsed_time / duration / timeout / ms / _sec / Interval

用法：
  python _b/tools/normalize_time.py            # 应用
  python _b/tools/normalize_time.py --dry-run  # 只看会改什么
"""

import argparse
import json
import msgpack
import os
import re

BASE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ROUTES = os.path.join(BASE, "stub", "routes.json")

SAFE_START = 1700000000          # 2023-11-15，早于任何 OBT 窗口
SAFE_END   = 2524608000          # 2050-01-01

# 明确是"窗口"的键名（小写匹配）
WINDOW_PATTERNS = [
    r"^starttime$", r"^endtime$", r"^opentime$", r"^closetime$",
    r"^periodstart$", r"^periodend$", r"^start_time$", r"^end_time$",
    r"^begin_time$", r"^expire_time$", r"^expired_at$", r"^expireat$",
    r"^open_time$", r"^close_time$", r"^availablefrom$", r"^availableto$",
    r"^release_time$", r"^delivery_start$", r"^delivery_end$",
]
# 明确不该动的（时长 / 耗时）
SKIP_PATTERNS = [
    r"elapsed", r"duration", r"timeout", r"interval", r"ms$", r"_sec$",
    r"_usec$", r"time_sec", r"lifetime", r"cooldown",
]

WINDOW_RE = [re.compile(p, re.I) for p in WINDOW_PATTERNS]
SKIP_RE = [re.compile(p, re.I) for p in SKIP_PATTERNS]


def is_window_key(k):
    if any(r.search(k) for r in SKIP_RE):
        return False
    return any(r.search(k) for r in WINDOW_RE)


def which_end(k):
    """返回 'start' / 'end' / None"""
    low = k.lower()
    if any(t in low for t in ("start", "begin", "from", "open")) and "close" not in low:
        return "start"
    if any(t in low for t in ("end", "finish", "to", "expire", "close", "deadline")):
        return "end"
    return None


def walk(o, changes, path=""):
    if isinstance(o, dict):
        for k in list(o.keys()):
            v = o[k]
            p = path + "/" + str(k)
            if isinstance(v, (int, float)) and not isinstance(v, bool) and is_window_key(str(k)):
                end = which_end(str(k))
                if end == "start" and v > SAFE_START:
                    changes.append((p, v, SAFE_START))
                    o[k] = SAFE_START
                elif end == "end" and v < SAFE_END:
                    changes.append((p, v, SAFE_END))
                    o[k] = SAFE_END
            elif isinstance(v, (dict, list)):
                walk(v, changes, p)
    elif isinstance(o, list):
        for i, v in enumerate(o):
            walk(v, changes, path + "[%d]" % i)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--dry-run", action="store_true")
    args = ap.parse_args()

    if not os.path.exists(ROUTES):
        print("找不到 routes.json:", ROUTES)
        return 2

    routes = json.load(open(ROUTES, encoding="utf-8"))
    total_changes = 0
    touched_files = 0

    for host, paths in routes.items():
        for path, methods in paths.items():
            for method, spec in methods.items():
                body = spec.get("body") if isinstance(spec, dict) else None
                if not isinstance(body, dict) or "__raw_hex" not in body:
                    continue
                raw = bytes.fromhex(body["__raw_hex"])
                try:
                    obj = msgpack.unpackb(raw, raw=False, strict_map_key=False)
                except Exception:
                    continue

                changes = []
                walk(obj, changes)
                if not changes:
                    continue

                total_changes += len(changes)
                touched_files += 1
                print(f"\n{host}  {method} {path}")
                for p, old, new in changes[:8]:
                    print(f"    {p}")
                    print(f"       {old}  ->  {new}")
                if len(changes) > 8:
                    print(f"    ... 其余 {len(changes)-8} 处")

                if not args.dry_run:
                    body["__raw_hex"] = msgpack.packb(obj, use_bin_type=True).hex()

    if args.dry_run:
        print(f"\n[dry-run] 共 {total_changes} 处窗口字段，涉及 {touched_files} 条响应，未写回")
        return 0

    if total_changes:
        json.dump(routes, open(ROUTES, "w", encoding="utf-8"), ensure_ascii=False, indent=1)
        print(f"\n已安全化 {total_changes} 处窗口字段（{touched_files} 条响应），写回 routes.json")
    else:
        print("没有需要处理的时间窗口")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
