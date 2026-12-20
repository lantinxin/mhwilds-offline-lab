# -*- coding: utf-8 -*-
# MHWilds Offline Kit - save conversion helper
#
# Converts Monster Hunter Wilds saves between two SteamID-bound containers.
#
#   Steam  (online era) : <Steam>\userdata\<SteamID32>\3065170\remote\win64_save\
#   GSE    (offline kit) : %APPDATA%\GSE Saves\3065170\remote\win64_save\
#
# The DSSS container itself is identical on both sides. Only the Mandarin
# encryption key differs, and that key is derived from the SteamID64 of the
# account that wrote the save. So "conversion" is:
#
#     plain = unpack_save(source_bytes, source_steamid64)
#     blob  = pack_save(plain, target_steamid64)
#
# No RSZ parsing is involved, so the save structure is preserved byte for byte.
#
# ---------------------------------------------------------------------------
# This file is part of the MHWilds Offline Kit and is licensed under the MIT
# License (see the LICENSE file in the kit root).
#
# It imports save_codec.py, which is a separate GNU GPL-3.0 component
# (Copyright (C) 2026 OranImp, from OranImp/Wilds-Beta-Transfer). See
# LICENSE-GPL-3.0.txt in this folder. The two components are kept separate and
# are invoked as distinct files, not linked into a single work.
# ---------------------------------------------------------------------------

from __future__ import annotations

import argparse
import json
import os
import shutil
import sys
import time
from pathlib import Path

try:
    import save_codec as sc
except ImportError:  # pragma: no cover - handled with a friendly message
    sys.stderr.write(
        "找不到 save_codec.py。请确认它与本脚本在同一目录（_b\\transfer\\）。\n"
    )
    raise

# ---------------------------------------------------------------------------
# Constants
# ---------------------------------------------------------------------------

BETA_APPID = "3065170"
FULL_APPID = "2246340"          # full release, used only for reporting
SAVE_SUBDIR = Path("remote") / "win64_save"
GSE_ROOT_NAME = "GSE Saves"

# Steam64 <-> Steam32 conversion offset
STEAM64_BASE = 76561197960265728

# DSSS plaintext header: u32 field count lives at offset 4.
#
# IMPORTANT: the field count is only meaningful per file kind.
#   data00-1.bin      -> meta/index file, field count 3 is NORMAL
#   data00NSlot.bin   -> character slot, 118 (full release) or 211 (current beta)
# Treating 3 as "old structure" for every file would mislabel the meta file.
META_FIELD_COUNT = 3
SLOT_FIELD_COUNTS = {
    3: "旧版角色结构（OBT 早期）",
    118: "正式版角色结构",
    211: "当前 Beta 角色结构",
}

# Some builds prefix files with SS4_ (Steam Cloud namespace). Both spellings
# appear in the wild, so treat them as the same slot.
def slot_key(name: str) -> str:
    n = name
    if n.startswith("SS4_"):
        n = n[4:]
    return n


def is_meta(name: str) -> bool:
    """data00-1.bin is the meta/index file, not a character slot."""
    return slot_key(name) == "data00-1.bin"


def classify(name: str, count: int | None) -> str:
    if count is None:
        return "无法读取"
    if is_meta(name):
        return "元数据文件" if count == META_FIELD_COUNT else f"元数据文件（字段 {count}，与预期不符）"
    return SLOT_FIELD_COUNTS.get(count, f"未知结构（字段 {count}）")


# ---------------------------------------------------------------------------
# SteamID discovery
# ---------------------------------------------------------------------------

def gse_root() -> Path | None:
    """%APPDATA%\\GSE Saves (Roaming, not Local)."""
    appdata = os.environ.get("APPDATA")
    if not appdata:
        return None
    p = Path(appdata) / GSE_ROOT_NAME
    return p if p.is_dir() else None


def gse_save_dir() -> Path | None:
    root = gse_root()
    if root is None:
        return None
    d = root / BETA_APPID / SAVE_SUBDIR
    return d if d.is_dir() else None


def gse_config_steamid() -> int | None:
    """account_steamid from GSE Saves\\settings\\configs.user.ini."""
    root = gse_root()
    if root is None:
        return None
    ini = root / "settings" / "configs.user.ini"
    if not ini.is_file():
        return None
    try:
        text = ini.read_text(encoding="utf-8", errors="replace")
    except OSError:
        return None
    for line in text.splitlines():
        s = line.strip()
        if s.startswith("account_steamid"):
            _, _, val = s.partition("=")
            val = val.strip()
            if val.isdigit():
                v = int(val)
                if STEAM64_BASE < v < STEAM64_BASE + 2 ** 32:
                    return v
    return None


def gse_force_steamid() -> int | None:
    """steam_settings\\force_steamid.txt next to steamclient64.dll."""
    here = Path(__file__).resolve().parent
    kit_root = here.parent.parent
    cand = kit_root / "_b" / "steam_emu" / "steamclient_mode" / "steam_settings" / "force_steamid.txt"
    if not cand.is_file():
        return None
    try:
        v = int(cand.read_text(encoding="utf-8", errors="replace").strip())
    except (OSError, ValueError):
        return None
    return v if STEAM64_BASE < v < STEAM64_BASE + 2 ** 32 else None


def steam_root_candidates() -> list[Path]:
    """Every plausible Steam install root."""
    out: list[Path] = []

    def add(p: Path | None) -> None:
        if p is None:
            return
        try:
            rp = p.resolve()
        except OSError:
            return
        if rp.is_dir() and rp not in out:
            out.append(rp)

    # 1) registry
    try:
        import winreg  # noqa: PLC0415  (Windows only)

        for hive, key in (
            (winreg.HKEY_CURRENT_USER, r"Software\Valve\Steam"),
            (winreg.HKEY_LOCAL_MACHINE, r"SOFTWARE\WOW6432Node\Valve\Steam"),
            (winreg.HKEY_LOCAL_MACHINE, r"SOFTWARE\Valve\Steam"),
        ):
            try:
                with winreg.OpenKey(hive, key) as k:
                    for value_name in ("SteamPath", "InstallPath"):
                        try:
                            v, _ = winreg.QueryValueEx(k, value_name)
                        except OSError:
                            continue
                        if v:
                            add(Path(str(v)))
            except OSError:
                continue
    except ImportError:
        pass

    # 2) common install locations
    for env in ("ProgramFiles(x86)", "ProgramFiles"):
        base = os.environ.get(env)
        if base:
            add(Path(base) / "Steam")

    # 3) library folders from libraryfolders.vdf
    seeds = list(out)
    for seed in seeds:
        vdf = seed / "steamapps" / "libraryfolders.vdf"
        if not vdf.is_file():
            continue
        try:
            text = vdf.read_text(encoding="utf-8", errors="replace")
        except OSError:
            continue
        import re

        for m in re.finditer(r'"path"\s+"([^"]+)"', text):
            raw = m.group(1).replace("\\\\", "\\")
            add(Path(raw))

    return out


def steam_accounts() -> list[dict]:
    """Accounts that own BETA_APPID, with their save dir and SteamID64."""
    found = []
    for root in steam_root_candidates():
        ud = root / "userdata"
        if not ud.is_dir():
            continue
        for acct in ud.iterdir():
            if not acct.is_dir() or not acct.name.isdigit():
                continue
            save_dir = acct / BETA_APPID / SAVE_SUBDIR
            if not save_dir.is_dir():
                continue
            found.append(
                {
                    "steam_root": str(root),
                    "steamid32": int(acct.name),
                    "steamid64": int(acct.name) + STEAM64_BASE,
                    "save_dir": str(save_dir),
                    "has_files": any(save_dir.glob("*.bin")),
                }
            )
    return found


def locate_steam_account(explicit: str | None) -> dict | None:
    """Pick the Steam account whose saves actually decrypt, not merely exist."""
    accts = steam_accounts()
    if explicit:
        want = explicit.strip()
        for a in accts:
            if want in (str(a["steamid64"]), str(a["steamid32"]), a["save_dir"]):
                return a
        # allow an explicit save directory that we did not discover
        p = Path(want)
        if p.is_dir():
            return {
                "steam_root": str(p.parents[3]) if len(p.parents) > 3 else "",
                "steamid32": 0,
                "steamid64": 0,
                "save_dir": str(p),
                "has_files": any(p.glob("*.bin")),
            }
        return None

    with_files = [a for a in accts if a["has_files"]]
    if len(with_files) == 1:
        return with_files[0]
    if len(with_files) > 1:
        # disambiguate by successful decryption
        for a in with_files:
            if detect_save_steamid(Path(a["save_dir"])) is not None:
                return a
        return with_files[0]
    return accts[0] if accts else None


# ---------------------------------------------------------------------------
# SteamID detection by trial decryption
# ---------------------------------------------------------------------------

def save_files(d: Path) -> list[Path]:
    if not d or not d.is_dir():
        return []
    return sorted(p for p in d.glob("*.bin") if p.is_file())


def detect_save_steamid(d: Path, candidates: list[int] | None = None) -> int | None:
    """Return the SteamID64 that decrypts the saves in *d*, or None.

    Never trusts a config file: a wrong key raises ChecksumError, so a
    successful unpack is the only reliable evidence.
    """
    files = save_files(d)
    if not files:
        return None

    cands: list[int] = []
    for c in (candidates or []):
        if c and c not in cands:
            cands.append(c)
    for c in (gse_config_steamid(), gse_force_steamid()):
        if c and c not in cands:
            cands.append(c)

    # plus every Steam account we can see
    for a in steam_accounts():
        if a["steamid64"] and a["steamid64"] not in cands:
            cands.append(a["steamid64"])

    # Prefer the smallest file: fastest to try and always present.
    ordered = sorted(files, key=lambda p: p.stat().st_size)
    for cand in cands:
        for f in ordered:
            try:
                sc.unpack_save(f.read_bytes(), cand)
            except Exception:
                continue
            return cand
    return None


def field_count(plain: bytes) -> int | None:
    if len(plain) < 8:
        return None
    return int.from_bytes(plain[4:8], "little")


# ---------------------------------------------------------------------------
# Save-generation (structure) compatibility
# ---------------------------------------------------------------------------
#
# Re-keying a save does NOT make an old save readable by a newer game build.
# The OBT client was patched several times and the save layout grew with it:
#
#                    online era (2025-02)      current build
#   data00-1.bin     plain 308,900  cnt=22     plain 688,916  cnt=35
#   character slot   field count 3             field count 211
#
# The count at plaintext offset 36 is the element count of the table that
# follows, and it decides the total plaintext length. A save from the online
# era therefore has a completely different shape, and the game rejects it with
# CSE-00200-0-0 ("The saved data has failed to load due to an error") even
# though the container decrypted perfectly.
#
# So before touching anything we fingerprint BOTH sides and refuse to mix
# generations. Converting within one generation is safe and remains allowed.

META_OFFSET_COUNT = 36


def meta_signature(plain: bytes) -> tuple[int, int] | None:
    """(element_count, plaintext_len) for a data00-1 meta file."""
    if len(plain) < META_OFFSET_COUNT + 4:
        return None
    cnt = int.from_bytes(plain[META_OFFSET_COUNT:META_OFFSET_COUNT + 4], "little")
    return cnt, len(plain)


def save_signature(d: Path, sid: int | None = None, only: list[Path] | None = None) -> dict | None:
    """Fingerprint a save folder: meta shape + per-slot field counts.

    *only* restricts the fingerprint to specific files. That matters for the
    Steam side, where the folder can hold both the online-era originals and
    later copies written by the offline kit: fingerprinting everything would
    mix two generations and hide a real mismatch.
    """
    files = only if only is not None else save_files(d)
    if not files:
        return None
    if sid is None:
        sid = detect_save_steamid(d)
    if sid is None:
        return None

    sig: dict = {"steamid": sid, "meta": None, "slots": {}, "plain_sizes": {}}
    for f in files:
        try:
            plain = sc.unpack_save(f.read_bytes(), sid)
        except Exception:
            continue
        sig["plain_sizes"][f.name] = len(plain)
        if is_meta(f.name):
            sig["meta"] = meta_signature(plain)
        else:
            sig["slots"][f.name] = field_count(plain)
    return sig


def generations_compatible(src_sig: dict, dst_sig: dict) -> tuple[bool, str]:
    """Decide whether two save folders belong to the same game generation.

    Only the *character slot* field count is authoritative: it is the value the
    game validates. Meta shape is used as a secondary signal so that a folder
    mixing an old meta file with new slots is caught too.
    """
    src_slots = {c for c in src_sig.get("slots", {}).values() if c is not None}
    dst_slots = {c for c in dst_sig.get("slots", {}).values() if c is not None}

    if not src_slots or not dst_slots:
        # Nothing to compare against on one side; allow, the caller warns.
        return True, ""

    if src_slots.isdisjoint(dst_slots):
        return False, (
            "源存档角色槽位字段数为 {0}，目标侧为 {1}，属于不同的游戏版本结构。"
            .format(sorted(src_slots), sorted(dst_slots))
        )

    # Same slot generation; still check the meta file agrees on element count.
    sm = src_sig.get("meta")
    dm = dst_sig.get("meta")
    if sm and dm and sm[0] != dm[0]:
        return False, (
            "源存档元数据表元素数为 {0}，目标侧为 {1}（元数据与角色槽位不配套）。"
            .format(sm[0], dm[0])
        )
    return True, ""


# ---------------------------------------------------------------------------
# Conversion
# ---------------------------------------------------------------------------

def backup_dir(create: bool = True) -> Path:
    here = Path(__file__).resolve().parent
    kit_root = here.parent.parent
    d = kit_root / "_backup" / ("saves-convert-" + time.strftime("%Y%m%d-%H%M%S"))
    if create:
        d.mkdir(parents=True, exist_ok=True)
    return d


def convert_file(src: Path, src_sid: int, dst_sid: int, dst: Path) -> dict:
    """Decrypt with src_sid, re-encrypt with dst_sid, write to dst."""
    raw = src.read_bytes()
    plain = sc.unpack_save(raw, src_sid)
    blob = sc.pack_save(plain, dst_sid)
    # round-trip guard: must decrypt back to the same plaintext with the new key
    verify = sc.unpack_save(blob, dst_sid)
    if verify != plain:
        raise RuntimeError("转换校验失败：重加密后的存档无法还原出相同明文")
    dst.parent.mkdir(parents=True, exist_ok=True)
    dst.write_bytes(blob)
    return {
        "source": str(src),
        "target": str(dst),
        "enc_bytes": len(raw),
        "plain_bytes": len(plain),
        "out_bytes": len(blob),
        "field_count": field_count(plain),
        "size_preserved": len(blob) == len(raw),
    }


def plan_pairs(src_dir: Path, dst_dir: Path, include_ss4: bool = False,
               direction: str = "steam2gse") -> list[tuple[Path, Path]]:
    """Map source save files onto target names.

    The hard part is picking WHICH source files form a consistent set.

    A Steam userdata folder accumulates saves from every era the player ran the
    game in, and the file name prefix is NOT a reliable generation marker:

        data00-1.bin / data001Slot.bin      -> 2025-02-15, old layout
        SS4_data00-1.bin / SS4_data002Slot.bin -> 2026-12-15, current layout

    Both spellings can coexist. What actually matters is the save *structure*:
    the meta file's table element count (offset 36) and the character slot's
    field count. Files that disagree belong to different game generations and
    must never be mixed.

    So: group the source files by generation, keep the group whose slot field
    count matches the target's, and take the meta file from that same group.
    Only if the target has no slots (first import) fall back to the newest set.
    """
    all_src = save_files(src_dir)
    if not all_src:
        return []

    # Decrypt once and record the structure of every candidate file.
    sid = detect_save_steamid(src_dir)
    if sid is None:
        return []

    info: list[dict] = []
    for f in all_src:
        try:
            plain = sc.unpack_save(f.read_bytes(), sid)
        except Exception:
            continue
        cnt = field_count(plain)
        info.append(
            {
                "path": f,
                "is_meta": is_meta(f.name),
                "count": cnt,
                "meta_count": meta_signature(plain)[0] if is_meta(f.name) else None,
                "mtime": f.stat().st_mtime,
            }
        )
    if not info:
        return []

    slots = [i for i in info if not i["is_meta"]]
    metas = [i for i in info if i["is_meta"]]

    # What generation does the target expect?
    dst_slots = set()
    for f in save_files(dst_dir):
        try:
            p = sc.unpack_save(f.read_bytes(), detect_save_steamid(dst_dir) or sid)
        except Exception:
            continue
        if not is_meta(f.name):
            dst_slots.add(field_count(p))

    if dst_slots:
        usable = [i for i in slots if i["count"] in dst_slots]
        if not usable:
            # Nothing matches; let the caller's compatibility check explain why.
            usable = slots
    else:
        # No target reference: take the newest generation present in the source.
        newest_count = max(slots, key=lambda i: i["mtime"])["count"] if slots else None
        usable = [i for i in slots if i["count"] == newest_count] or slots

    usable_counts = {i["count"] for i in usable}

    # Pick the meta file that belongs to the same generation. The meta file
    # carries a table whose element count grows with the game version, so take
    # the newest meta when several exist, preferring one that is internally
    # consistent with the chosen slots.
    chosen_meta = None
    if metas:
        chosen_meta = max(metas, key=lambda i: i["mtime"])

    chosen = list(usable)
    if chosen_meta is not None:
        chosen.append(chosen_meta)

    # Ordering: meta first, then slots by name, matching how the game writes.
    chosen.sort(key=lambda i: (0 if i["is_meta"] else 1, i["path"].name))

    dst_files = save_files(dst_dir)
    existing = {slot_key(p.name): p.name for p in dst_files}
    if dst_files:
        dst_uses_prefix = any(p.name.startswith("SS4_") for p in dst_files)
    else:
        dst_uses_prefix = (direction == "steam2gse")

    pairs = []
    for i in chosen:
        s = i["path"]
        k = slot_key(s.name)
        if k in existing:
            name = existing[k]
        else:
            name = ("SS4_" + k) if dst_uses_prefix else k
        pairs.append((s, dst_dir / name))
    return pairs


def stale_target_files(pairs: list[tuple[Path, Path]], dst_dir: Path) -> list[Path]:
    """Target slot files that the conversion does not refresh.

    Leaving an old slot behind is what produced the CSE-00200-0-0 report:
    a leftover ``SS4_data001Slot.bin`` from the previous generation stayed in
    the folder while the meta file was replaced, so the game saw a slot whose
    structure no longer matched the index.
    """
    refreshed = {slot_key(d.name) for _, d in pairs}
    out = []
    for f in save_files(dst_dir):
        if slot_key(f.name) not in refreshed:
            out.append(f)
    return out


def do_convert(args) -> int:
    src_dir = Path(args.src_dir) if args.src_dir else None
    dst_dir = Path(args.dst_dir) if args.dst_dir else None

    # Resolve the source directory first, then the target. Doing both in one
    # pass used to invert the two for gse2steam.
    if not src_dir:
        if args.direction == "steam2gse":
            acct = locate_steam_account(args.steam_account)
            if not acct:
                print("未找到 Steam 存档目录。")
                cands = steam_root_candidates()
                print("  已查找: " + (", ".join(str(p) for p in cands) if cands else "(无 Steam 安装)"))
                return 2
            src_dir = Path(acct["save_dir"])
        else:
            src_dir = gse_save_dir()
            if src_dir is None:
                print("未找到 GSE 存档目录（%APPDATA%\\GSE Saves\\3065170\\remote\\win64_save）。")
                print("  请先运行菜单 [5] 用 steamclient 模式启动过一次游戏，让模拟层建立存档目录。")
                return 2

    if not src_dir or not src_dir.is_dir():
        print(f"源目录不存在: {src_dir}")
        return 2

    if not save_files(src_dir):
        print(f"源目录里没有 .bin 存档: {src_dir}")
        return 2

    if not dst_dir:
        if args.direction == "steam2gse":
            dst_dir = gse_save_dir()
            if dst_dir is None:
                print("未找到 GSE 存档目录（%APPDATA%\\GSE Saves\\3065170\\remote\\win64_save）。")
                print("  请先运行菜单 [5] 用 steamclient 模式启动过一次游戏，让模拟层建立存档目录。")
                return 2
        else:
            acct = locate_steam_account(args.steam_account)
            if not acct:
                print("未找到 Steam 存档目录。")
                cands = steam_root_candidates()
                print("  已查找: " + (", ".join(str(p) for p in cands) if cands else "(无 Steam 安装)"))
                return 2
            dst_dir = Path(acct["save_dir"])

    src_sid = detect_save_steamid(src_dir, [args.src_steamid] if args.src_steamid else None)
    if src_sid is None:
        print("无法确定源存档的 SteamID（试解全部失败）。")
        print("  可能原因：存档来自其它账号，或文件已损坏。")
        print(f"  源目录: {src_dir}")
        return 3

    # Resolve the target key. Preference order:
    #   1) explicit --dst-steamid
    #   2) whatever the target directory's own saves decrypt with (most reliable)
    #   3) GSE config for steam2gse / Steam account dir name for gse2steam
    dst_sid = args.dst_steamid
    if dst_sid is None and dst_dir and dst_dir.is_dir() and save_files(dst_dir):
        dst_sid = detect_save_steamid(dst_dir)
    if dst_sid is None:
        if args.direction == "steam2gse":
            dst_sid = gse_config_steamid() or gse_force_steamid()
        else:
            acct = locate_steam_account(args.steam_account)
            if acct:
                dst_sid = acct["steamid64"]
    if dst_sid is None:
        print("无法确定目标 SteamID。")
        print("  请用 --dst-steamid 显式指定，或先用菜单 [5] 启动一次游戏让目标侧生成存档。")
        return 3

    if src_sid == dst_sid:
        print(f"源与目标 SteamID 相同（{src_sid}），无需转换。")
        return 0

    # ---- 结构兼容性预检（关键）----
    # 换密钥不会让旧版本的存档变成新版本能读的存档。在线期存档和当前版本
    # 的存档结构完全不同，混用会被游戏以 CSE-00200-0-0 拒绝加载。
    #
    # 源侧只对「实际会被转换的那些文件」做指纹：Steam 目录里可能同时存在
    # 在线期原生存档和离线工具包写入的副本，全量指纹会把两代混在一起。
    plan_src_files = plan_pairs(src_dir, dst_dir, include_ss4=args.include_ss4,
                                direction=args.direction)
    src_only = [s for s, _ in plan_src_files]
    src_sig = save_signature(src_dir, src_sid, only=src_only)
    dst_sig = save_signature(dst_dir, dst_sid)
    if src_sig and dst_sig:
        ok, why = generations_compatible(src_sig, dst_sig)
        if not ok:
            print()
            print("  [拒绝] 两侧存档结构不兼容，转换后游戏无法加载。")
            print(f"         {why}")
            print()
            print("  说明：换密钥只改加密身份，不改存档结构。")
            print("        在线期（OBT 早期）的存档结构比当前版本旧，")
            print("        即使密钥换对了，游戏也会报 CSE-00200-0-0。")
            print()
            print("  两侧结构对照：")
            print(f"    源  : 槽位字段 {sorted(src_sig['slots'].values())}  "
                  f"元数据 {src_sig['meta']}")
            print(f"    目标: 槽位字段 {sorted(dst_sig['slots'].values())}  "
                  f"元数据 {dst_sig['meta']}")
            print()
            print("  可选做法：")
            print("    1) 用同一代游戏重新在线玩一次再导出（结构才会一致）")
            print("    2) 不要覆盖目标侧存档；如已覆盖，从 _backup 还原")
            return 5

    pairs = plan_pairs(src_dir, dst_dir, include_ss4=args.include_ss4, direction=args.direction)
    print(f"源   : {src_dir}")
    print(f"        SteamID64 = {src_sid}")
    print(f"目标 : {dst_dir}")
    print(f"        SteamID64 = {dst_sid}")
    print(f"文件 : {len(pairs)} 个")

    # Files in the source folder that belong to a different generation are not
    # converted; say so explicitly instead of silently ignoring them.
    picked = {s.name for s, _ in pairs}
    skipped = [p.name for p in save_files(src_dir) if p.name not in picked]
    if skipped:
        print(f"跳过 : {', '.join(skipped)}（属于另一代存档结构，不能混用）")

    stale = stale_target_files(pairs, dst_dir)
    if stale:
        print(f"清理 : {', '.join(p.name for p in stale)}"
              "（目标侧旧代残留，不清理会让游戏报 CSE-00200-0-0）")
    print()

    if args.dry_run:
        for s, d in pairs:
            print(f"  [试运行] {s.name}  ->  {d.name}")
        if stale:
            for p in stale:
                print(f"  [试运行] 删除 {p.name}")
        print("\n（试运行，未写入任何文件）")
        return 0

    bdir = backup_dir()
    results = []
    for s, d in pairs:
        if d.exists():
            bak = bdir / (d.name + ".before")
            shutil.copy2(d, bak)
            print(f"  备份目标 {d.name} -> {bak}")
        r = convert_file(s, src_sid, dst_sid, d)
        results.append(r)
        print(
            "  [OK] {0} -> {1}  {2} B / 明文 {3} B / 字段 {4}{5}".format(
                s.name,
                d.name,
                r["enc_bytes"],
                r["plain_bytes"],
                r["field_count"],
                "" if r["size_preserved"] else "  [注意] 大小变化",
            )
        )

    # Remove stale slot files AFTER the new ones are written, so an
    # interruption never leaves the folder empty.
    removed = []
    for p in stale:
        try:
            bak = bdir / (p.name + ".stale")
            shutil.copy2(p, bak)
            p.unlink()
            removed.append(p.name)
            print(f"  清理旧代残留 {p.name} -> {bak}")
        except OSError as e:
            print(f"  [注意] 无法删除 {p.name}: {e}")

    # structural advisory: only character slots carry a meaningful version
    slots = [
        (Path(r["target"]).name, r["field_count"])
        for r in results
        if not is_meta(Path(r["target"]).name)
    ]
    odd = sorted({c for _, c in slots if c is not None and c not in SLOT_FIELD_COUNTS})
    old = sorted({c for _, c in slots if c == 3})
    if odd:
        print()
        print("  [注意] 角色槽位字段数不在已知范围内: " + ", ".join(str(c) for c in odd))
        print("         转换只换密钥、不改结构；若游戏读不出，说明该存档版本与当前游戏不匹配。")
    elif old:
        print()
        print("  [注意] 有角色槽位是旧版结构（字段数 3），当前游戏可能需要更新的结构。")
        print("         转换本身是成功的，能否读取由游戏版本决定。")

    print()
    print(f"完成：{len(results)} 个文件。原文件已备份到 {bdir}")
    if args.json:
        print(json.dumps(results, ensure_ascii=False, indent=2))
    return 0


# ---------------------------------------------------------------------------
# Status
# ---------------------------------------------------------------------------

def do_status(args) -> int:
    print("=== 存档位置与 SteamID ===")
    print()

    gse_dir = gse_save_dir()
    cfg_sid = gse_config_steamid()
    force_sid = gse_force_steamid()

    print("[GSE 离线工具包]")
    if gse_dir:
        print(f"  目录   : {gse_dir}")
        files = save_files(gse_dir)
        print(f"  文件   : {len(files)} 个")
        real = detect_save_steamid(gse_dir)
        print(f"  配置 ID: {cfg_sid if cfg_sid else '(未配置)'}   (configs.user.ini)")
        if force_sid:
            print(f"  强制 ID: {force_sid}   (force_steamid.txt)")
        print(f"  实际 ID: {real if real else '(试解失败)'}")
        if cfg_sid and real and cfg_sid != real:
            print("  [注意] 配置 ID 与存档实际密钥不一致，转换时以「实际 ID」为准。")
        for f in files:
            print(f"    {f.name}  {f.stat().st_size:,} B")
    else:
        print("  目录   : (不存在) —— 先用菜单 [5] 启动过一次游戏")
    print()

    print("[Steam 在线期存档]")
    accts = steam_accounts()
    if not accts:
        print("  未发现带 3065170 存档的 Steam 账号。")
    for a in accts:
        print(f"  目录   : {a['save_dir']}")
        print(f"  SteamID: {a['steamid64']}  (SteamID32 {a['steamid32']})")
        d = Path(a["save_dir"])
        files = save_files(d)
        real = detect_save_steamid(d) if files else None
        print(f"  文件   : {len(files)} 个")
        print(f"  实际 ID: {real if real else '(试解失败 / 无文件)'}")
        for f in files:
            try:
                plain = sc.unpack_save(f.read_bytes(), real) if real else b""
                fc = field_count(plain) if plain else None
            except Exception:
                fc = None
            print(f"    {f.name}  {f.stat().st_size:,} B  字段 {fc}  ({classify(f.name, fc)})")
        print()

    print("提示：转换只更换 DSSS 容器的加密密钥，不改动存档内部结构。")
    return 0


# ---------------------------------------------------------------------------
# CLI
# ---------------------------------------------------------------------------

def build_parser() -> argparse.ArgumentParser:
    p = argparse.ArgumentParser(
        description="MHWilds 存档 SteamID 转换（Steam 在线期 <-> GSE 离线工具包）",
        formatter_class=argparse.RawDescriptionHelpFormatter,
    )
    sub = p.add_subparsers(dest="cmd", required=True)

    st = sub.add_parser("status", help="显示两侧存档位置与 SteamID")
    st.set_defaults(func=do_status)

    cv = sub.add_parser("convert", help="执行转换")
    cv.add_argument(
        "--direction",
        choices=["steam2gse", "gse2steam"],
        default="steam2gse",
        help="转换方向（默认 steam2gse：把在线期存档导入离线工具包）",
    )
    cv.add_argument("--src-dir", help="源存档目录（默认自动探测）")
    cv.add_argument("--dst-dir", help="目标存档目录（默认自动探测）")
    cv.add_argument("--src-steamid", type=int, help="源 SteamID64（默认试解反推）")
    cv.add_argument("--dst-steamid", type=int, help="目标 SteamID64（默认自动探测）")
    cv.add_argument("--steam-account", help="指定 Steam 账号（SteamID64/32 或存档目录）")
    cv.add_argument(
        "--include-ss4",
        action="store_true",
        help="同时转换带 SS4_ 前缀的副本（默认跳过，因为那些通常是离线工具包自己写入的）",
    )
    cv.add_argument("--dry-run", action="store_true", help="只显示计划，不写文件")
    cv.add_argument("--json", action="store_true", help="额外输出 JSON 结果")
    cv.set_defaults(func=do_convert)
    return p


def main(argv: list[str] | None = None) -> int:
    args = build_parser().parse_args(argv)
    try:
        return args.func(args)
    except sc.ChecksumError as e:
        print(f"解密失败（密钥不匹配）: {e}", file=sys.stderr)
        print("提示：存档来自其它 SteamID，请用 --src-steamid 指定，或先确认存档来源。", file=sys.stderr)
        return 4
    except KeyboardInterrupt:
        return 130


if __name__ == "__main__":
    sys.exit(main())
