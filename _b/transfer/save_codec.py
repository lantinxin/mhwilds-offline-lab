# -*- coding: utf-8 -*-
# Wilds Beta Transfer - Built-in RE Engine DSSS / Mandarin save codec
# Copyright (C) 2026 OranImp
#
# This program is free software: you can redistribute it and/or modify
# it under the terms of the GNU General Public License as published by
# the Free Software Foundation, either version 3 of the License, or
# (at your option) any later version.
#
# This program is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
# GNU General Public License for more details.
#
# You should have received a copy of the GNU General Public License
# along with this program.  If not, see <https://www.gnu.org/licenses/>.
#
# RE Engine DSSS / Mandarin save format and algorithm reference:
# kvasszn/ree-save-editor (GNU GPL-3.0) https://github.com/kvasszn/ree-save-editor
"""Built-in DSSS / Mandarin save codec for Monster Hunter Wilds."""

from pathlib import Path
import ctypes
import ctypes.util
import struct
import sys
import zlib

MASK64 = 0xFFFFFFFFFFFFFFFF
MASK32 = 0xFFFFFFFF

SM_ADD = 0x9E3779B97F4A7C15
SM_MUL1 = 0xBF58476D1CE4E5B9
SM_MUL2 = 0x94D049BB133111EB

K0 = 0xC3A5C85C97CB3127
K1 = 0xB492B66FBE98F273
K2 = 0x9AE16A3B2F90404F

WILDS_SEED_RSA = 0xBFACF76C3F96
WILDS_SEED_ENC = 0x7A36955255266CED

ELGAMAL_P = int.from_bytes(
    bytes.fromhex("f33b6fb972a0b72515e45c391829e182ad8a9bdc0a64d3444d79c810ab863717"),
    "little",
)
ELGAMAL_Q = int.from_bytes(
    bytes.fromhex("f99db75c39d0db920a72ae1c8c9470c156c54d6e05b269a2a63c648855c39b0b"),
    "little",
)
ELGAMAL_R = int.from_bytes(
    bytes.fromhex("e66f544afcce68c5ef07b9a07b277585344a1db61376e831f73b9fbd5f44f715"),
    "little",
)
RSA_N = int.from_bytes(
    bytes.fromhex(
        "4fa448364f5b3507e945075cc21994bdedef96962c74d53159d50a5c62ed5086"
        "4885ddfe79705dfad0b638220ca2299fccae152164590cc89d33698452a8f641"
        "6107a6952f126bb21ee3e332d2285db728c09bfa8cbd4c3b13b358b9838dea7c"
        "f39dc12e37066a09cf7809a0d0ea06c3bbaa14776400f403f863ed83b5bdd3c2"
    ),
    "little",
)

BLOCK_UNIT = 0x4000
AUTH_SIZE = 0x210

FLAG_DEFLATE = 0x8
FLAG_MANDARIN = 0x10

_AES_SBOX = bytes.fromhex(
    "637c777bf26b6fc53001672bfed7ab76ca82c97dfa5947f0add4a2af9ca472c0"
    "b7fd9326363ff7cc34a5e5f171d8311504c723c31896059a071280e2eb27b275"
    "09832c1a1b6e5aa0523bd6b329e32f8453d100ed20fcb15b6acbbe394a4c58cf"
    "d0efaafb434d338545f9027f503c9fa851a3408f929d38f5bcb6da2110fff3d2"
    "cd0c13ec5f974417c4a77e3d645d197360814fdc222a908846eeb814de5e0bdb"
    "e0323a0a4906245cc2d3ac629195e479e7c8376d8dd54ea96c56f4ea657aae08"
    "ba78252e1ca6b4c6e8dd741f4bbd8b8a703eb5664803f60e613557b986c11d9e"
    "e1f8981169d98e949b1e87e9ce5528df8ca1890dbfe6426841992d0fb054bb16"
)


class ChecksumError(Exception):
    """Raised when Mandarin block authentication or CityHash64 verification fails."""


def _sm64(state: int) -> int:
    """Advance SplitMix64 state and return mixed output."""
    state = (state + SM_ADD) & MASK64
    z = state
    z = ((z ^ (z >> 30)) * SM_MUL1) & MASK64
    z = ((z ^ (z >> 27)) * SM_MUL2) & MASK64
    return z ^ (z >> 31)


def murmur3_32(data: bytes, seed: int = 0xFFFFFFFF) -> int:
    """Compute MurmurHash3 x86_32 hash over bytes."""
    c1, c2 = 0xCC9E2D51, 0x1B873593
    h = seed & MASK32
    aligned_len = len(data) & ~3
    for offset in range(0, aligned_len, 4):
        k = int.from_bytes(data[offset:offset + 4], "little")
        k = (k * c1) & MASK32
        k = ((k << 15) | (k >> 17)) & MASK32
        k = (k * c2) & MASK32
        h ^= k
        h = ((h << 13) | (h >> 19)) & MASK32
        h = (h * 5 + 0xE6546B64) & MASK32
    tail = data[aligned_len:]
    if tail:
        k = 0
        if len(tail) >= 3:
            k ^= tail[2] << 16
        if len(tail) >= 2:
            k ^= tail[1] << 8
        k ^= tail[0]
        k = (k * c1) & MASK32
        k = ((k << 15) | (k >> 17)) & MASK32
        k = (k * c2) & MASK32
        h ^= k
    h ^= len(data)
    h ^= h >> 16
    h = (h * 0x85EBCA6B) & MASK32
    h ^= h >> 13
    h = (h * 0xC2B2AE35) & MASK32
    h ^= h >> 16
    return h


def _rot64(val: int, shift: int) -> int:
    return val if shift == 0 else ((val >> shift) | (val << (64 - shift))) & MASK64


def _shift_mix(val: int) -> int:
    return (val ^ (val >> 47)) & MASK64


def _byteswap64(val: int) -> int:
    return int.from_bytes(val.to_bytes(8, "little"), "big")


def _hash_len16(u: int, v: int, mul: int) -> int:
    a = ((u ^ v) * mul) & MASK64
    a ^= a >> 47
    b = ((v ^ a) * mul) & MASK64
    b ^= b >> 47
    return (b * mul) & MASK64


def _hash_len16_uv(u: int, v: int) -> int:
    return _hash_len16(u, v, 0x9DDFEA08EB382D69)


def _weak32(w: int, x: int, y: int, z: int, a: int, b: int) -> tuple[int, int]:
    a = (a + w) & MASK64
    b = _rot64((b + a + z) & MASK64, 21)
    c = a
    a = (a + x) & MASK64
    a = (a + y) & MASK64
    b = (b + _rot64(a, 44)) & MASK64
    return (a + z) & MASK64, (b + c) & MASK64


def cityhash64(data: bytes) -> int:
    """Compute CityHash64 compatible with cityhasher-rs."""
    length = len(data)

    def fetch64(offset: int) -> int:
        return struct.unpack_from("<Q", data, offset)[0]

    def fetch32(offset: int) -> int:
        return struct.unpack_from("<I", data, offset)[0]

    if length <= 16:
        if length >= 8:
            mul = (K2 + length * 2) & MASK64
            a = (fetch64(0) + K2) & MASK64
            b = fetch64(length - 8)
            c = (_rot64(b, 37) * mul + a) & MASK64
            d = ((_rot64(a, 25) + b) * mul) & MASK64
            return _hash_len16(c, d, mul)
        if length >= 4:
            mul = (K2 + length * 2) & MASK64
            a = fetch32(0)
            return _hash_len16((length + (a << 3)) & MASK64, fetch32(length - 4), mul)
        if length > 0:
            a = data[0]
            b = data[length >> 1]
            c = data[length - 1]
            y = a + (b << 8)
            z = (length + (c << 2)) & MASK32
            return (_shift_mix((y * K2) ^ ((z * K0) & MASK64)) * K2) & MASK64
        return K2

    if length <= 32:
        mul = (K2 + length * 2) & MASK64
        a = (fetch64(0) * K1) & MASK64
        b = fetch64(8)
        c = (fetch64(length - 8) * mul) & MASK64
        d = (fetch64(length - 16) * K2) & MASK64
        return _hash_len16(
            (_rot64(a + b, 43) + _rot64(c, 30) + d) & MASK64,
            (a + _rot64((b + K2) & MASK64, 18) + c) & MASK64,
            mul,
        )

    if length <= 64:
        mul = (K2 + length * 2) & MASK64
        a = (fetch64(0) * K2) & MASK64
        b = fetch64(8)
        c = fetch64(length - 24)
        d = fetch64(length - 32)
        e = (fetch64(16) * K2) & MASK64
        f = (fetch64(24) * 9) & MASK64
        g = fetch64(length - 8)
        h = (fetch64(length - 16) * mul) & MASK64
        u = (_rot64(a + g, 43) + (_rot64(b, 30) + c) * 9) & MASK64
        v = (((a + g) ^ d) + f + 1) & MASK64
        w = (_byteswap64(((u + v) * mul) & MASK64) + h) & MASK64
        x = (_rot64(e + f, 42) + c) & MASK64
        y = ((_byteswap64(((v + w) * mul) & MASK64) + g) * mul) & MASK64
        z = (e + f + c) & MASK64
        a2 = (_byteswap64(((x + z) * mul + y) & MASK64) + b) & MASK64
        b2 = _shift_mix(((z + a2) * mul + d + h) & MASK64) * mul & MASK64
        return (b2 + x) & MASK64

    x = fetch64(length - 40)
    y = (fetch64(length - 16) + fetch64(length - 56)) & MASK64
    z = _hash_len16_uv((fetch64(length - 48) + length) & MASK64, fetch64(length - 24))
    v = _weak32(
        fetch64(length - 64),
        fetch64(length - 56),
        fetch64(length - 48),
        fetch64(length - 40),
        length,
        z,
    )
    w = _weak32(
        fetch64(length - 32),
        fetch64(length - 24),
        fetch64(length - 16),
        fetch64(length - 8),
        (y + K1) & MASK64,
        x,
    )
    x = (x * K1 + fetch64(0)) & MASK64

    offset = 0
    while offset + 64 <= length - 1:
        c8 = fetch64(offset + 8)
        c48 = fetch64(offset + 48)
        c40 = fetch64(offset + 40)
        c16 = fetch64(offset + 16)
        x = (_rot64((x + y + v[0] + c8) & MASK64, 37) * K1) & MASK64
        y = (_rot64((y + v[1] + c48) & MASK64, 42) * K1) & MASK64
        x ^= w[1]
        y = (y + v[0] + c40) & MASK64
        z = (_rot64((z + w[0]) & MASK64, 33) * K1) & MASK64
        v = _weak32(
            fetch64(offset),
            fetch64(offset + 8),
            fetch64(offset + 16),
            fetch64(offset + 24),
            (v[1] * K1) & MASK64,
            (x + w[0]) & MASK64,
        )
        w = _weak32(
            fetch64(offset + 32),
            fetch64(offset + 40),
            fetch64(offset + 48),
            fetch64(offset + 56),
            (z + w[1]) & MASK64,
            (y + c16) & MASK64,
        )
        z, x = x, z
        offset += 64

    return _hash_len16_uv(
        (_hash_len16_uv(v[0], w[0]) + _shift_mix(y) * K1 + z) & MASK64,
        (_hash_len16_uv(v[1], w[1]) + x) & MASK64,
    )


def _load_openssl_ofb():
    """Locate OpenSSL 3 libcrypto and configure EVP AES-128-OFB function signatures."""
    candidates = [
        Path(sys.executable).resolve().parent / "libcrypto-3.dll",
        Path(sys.base_prefix) / "DLLs" / "libcrypto-3.dll",
    ]
    for lib_name in ("libcrypto-3", "crypto"):
        found = ctypes.util.find_library(lib_name)
        if found:
            candidates.append(found)

    for candidate in candidates:
        if isinstance(candidate, Path) and not candidate.is_file():
            continue
        try:
            lib = ctypes.CDLL(str(candidate))
            required = (
                "EVP_aes_128_ofb",
                "EVP_CIPHER_CTX_new",
                "EVP_EncryptInit_ex",
                "EVP_EncryptUpdate",
                "EVP_CIPHER_CTX_free",
            )
            if not all(hasattr(lib, name) for name in required):
                continue
            lib.EVP_aes_128_ofb.restype = ctypes.c_void_p
            lib.EVP_aes_128_ofb.argtypes = []
            lib.EVP_CIPHER_CTX_new.restype = ctypes.c_void_p
            lib.EVP_CIPHER_CTX_new.argtypes = []
            lib.EVP_EncryptInit_ex.restype = ctypes.c_int
            lib.EVP_EncryptInit_ex.argtypes = [
                ctypes.c_void_p,
                ctypes.c_void_p,
                ctypes.c_void_p,
                ctypes.c_char_p,
                ctypes.c_char_p,
            ]
            lib.EVP_EncryptUpdate.restype = ctypes.c_int
            lib.EVP_EncryptUpdate.argtypes = [
                ctypes.c_void_p,
                ctypes.c_char_p,
                ctypes.POINTER(ctypes.c_int),
                ctypes.c_char_p,
                ctypes.c_int,
            ]
            lib.EVP_CIPHER_CTX_free.restype = None
            lib.EVP_CIPHER_CTX_free.argtypes = [ctypes.c_void_p]
            cipher = lib.EVP_aes_128_ofb()
            if cipher:
                return lib, cipher
        except OSError:
            continue
    return None


_OPENSSL_OFB = _load_openssl_ofb()


def _aes128_ofb_openssl(key: bytes, iv: bytes, data: bytes) -> bytes | None:
    if _OPENSSL_OFB is None:
        return None
    lib, cipher = _OPENSSL_OFB
    ctx = lib.EVP_CIPHER_CTX_new()
    if not ctx:
        return None
    try:
        if lib.EVP_EncryptInit_ex(ctx, cipher, None, key, iv) != 1:
            return None
        out = ctypes.create_string_buffer(len(data) + 16)
        outlen = ctypes.c_int(0)
        if lib.EVP_EncryptUpdate(ctx, out, ctypes.byref(outlen), data, len(data)) != 1:
            return None
        if outlen.value != len(data):
            return None
        return out.raw[:outlen.value]
    finally:
        lib.EVP_CIPHER_CTX_free(ctx)


def _aes128_ofb_cryptography(key: bytes, iv: bytes, data: bytes) -> bytes | None:
    try:
        from cryptography.hazmat.primitives.ciphers import Cipher, algorithms
        try:
            from cryptography.hazmat.decrepit.ciphers.modes import OFB
        except ImportError:
            from cryptography.hazmat.primitives.ciphers.modes import OFB
    except ImportError:
        return None
    enc = Cipher(algorithms.AES(key), OFB(iv)).encryptor()
    return enc.update(data) + enc.finalize()


def _xtime(a: int) -> int:
    a <<= 1
    if a & 0x100:
        a ^= 0x11B
    return a & 0xFF


def _shift_rows(s: list[int]) -> list[int]:
    return [
        s[0], s[5], s[10], s[15],
        s[4], s[9], s[14], s[3],
        s[8], s[13], s[2], s[7],
        s[12], s[1], s[6], s[11],
    ]


def _mix_columns(s: list[int]) -> list[int]:
    out = []
    for c in range(4):
        col = s[4 * c:4 * c + 4]
        out.append(_xtime(col[0]) ^ (_xtime(col[1]) ^ col[1]) ^ col[2] ^ col[3])
        out.append(col[0] ^ _xtime(col[1]) ^ (_xtime(col[2]) ^ col[2]) ^ col[3])
        out.append(col[0] ^ col[1] ^ _xtime(col[2]) ^ (_xtime(col[3]) ^ col[3]))
        out.append((_xtime(col[0]) ^ col[0]) ^ col[1] ^ col[2] ^ _xtime(col[3]))
    return out


def _aes128_ofb_pure(key: bytes, iv: bytes, data: bytes) -> bytes:
    """Pure-Python AES-128-OFB fallback."""
    if not data:
        return b""
    sbox = _AES_SBOX
    rcon = (0x01, 0x02, 0x04, 0x08, 0x10, 0x20, 0x40, 0x80, 0x1B, 0x36)
    w = [list(key[i * 4:i * 4 + 4]) for i in range(4)]
    for i in range(4, 44):
        t = list(w[i - 1])
        if i % 4 == 0:
            t = t[1:] + t[:1]
            t = [sbox[b] for b in t]
            t[0] ^= rcon[i // 4 - 1]
        w.append([w[i - 4][j] ^ t[j] for j in range(4)])

    def encrypt_block(block: bytes) -> bytes:
        state = [block[r + 4 * c] for c in range(4) for r in range(4)]

        def add_round_key(rnd: int) -> None:
            for c in range(4):
                for r in range(4):
                    state[r + 4 * c] ^= w[rnd * 4 + c][r]

        add_round_key(0)
        for rnd in range(1, 11):
            state[:] = [sbox[b] for b in state]
            state = _shift_rows(state)
            if rnd != 10:
                state = _mix_columns(state)
            add_round_key(rnd)
        return bytes(state)

    out = bytearray()
    prev = iv
    for i in range(0, len(data), 16):
        ks = encrypt_block(prev)
        prev = ks
        chunk = data[i:i + 16]
        out.extend(a ^ b for a, b in zip(chunk, ks))
    return bytes(out)


def aes128_ofb(key: bytes, iv: bytes, data: bytes) -> bytes:
    """Apply AES-128-OFB keystream (encrypt and decrypt are identical)."""
    if len(key) != 16 or len(iv) != 16:
        raise ValueError("AES-128-OFB requires 16-byte key and IV")
    if len(data) == 0:
        return b""
    res = _aes128_ofb_openssl(key, iv, data)
    if res is not None:
        return res
    res = _aes128_ofb_cryptography(key, iv, data)
    if res is not None:
        return res
    return _aes128_ofb_pure(key, iv, data)


def _mandarin_block_sizes(decrypted_len: int) -> tuple[list[int], int]:
    n_pot = int((decrypted_len & 0x3FFF) != 0) + (decrypted_len >> 14)
    sizes = []
    state = WILDS_SEED_ENC
    for _ in range(n_pot):
        sizes.append((state & 7) + 1)
        state = _sm64(state)
    return sizes, state


def _real_block_count(sizes: list[int], total_len: int) -> int:
    leftover = total_len
    num_real = 0
    for s in sizes:
        num_real += 1
        if leftover <= s * BLOCK_UNIT:
            break
        leftover -= s * BLOCK_UNIT
    return num_real


def mandarin_decrypt(encrypted: bytes, decrypted_len: int, key: int) -> bytes:
    """Decrypt a Mandarin payload using SteamID64 key."""
    sizes, state = _mandarin_block_sizes(decrypted_len)
    num_real = _real_block_count(sizes, decrypted_len)
    state = (state + (~key & MASK64)) & MASK64

    out = bytearray(decrypted_len)
    remaining = decrypted_len
    dec_start = 0
    enc_start = 0

    for i in range(num_real):
        block_size = sizes[i] * BLOCK_UNIT
        enc_read = block_size + AUTH_SIZE
        buf = bytearray(encrypted[enc_start:enc_start + enc_read])
        if len(buf) < enc_read:
            raise ChecksumError(f"Block {i} out of bounds: need {enc_read}, got {len(buf)}")

        k16 = bytearray(16)
        iv16 = bytearray(16)
        for j in range(16):
            state = _sm64(state)
            k16[j] = state & 0xFF
            iv16[j] = (state >> 8) & 0xFF

        for j in range(AUTH_SIZE):
            state = _sm64(state)
            buf[j] ^= state & 0xFF

        target_checksum = struct.unpack_from("<Q", buf, 0x200)[0]
        plain = aes128_ofb(bytes(k16), bytes(iv16), bytes(buf[AUTH_SIZE:]))
        n_copy = min(block_size, remaining)
        checksum = cityhash64(plain[:n_copy])
        if checksum != target_checksum:
            raise ChecksumError(
                f"Block {i} CityHash64 mismatch (expected {target_checksum:#x}, got {checksum:#x})"
            )

        out[dec_start:dec_start + n_copy] = plain[:n_copy]
        remaining = (remaining - block_size) & MASK64
        dec_start += n_copy
        enc_start += enc_read

    return bytes(out)


def mandarin_encrypt(data: bytes, key: int) -> bytes:
    """Encrypt a Mandarin payload using SteamID64 key."""
    sizes, state = _mandarin_block_sizes(len(data))
    num_real = _real_block_count(sizes, len(data))
    state = (state + (~key & MASK64)) & MASK64

    inv_key = ~key & MASK64
    u = inv_key % ELGAMAL_Q
    s_elg = pow(ELGAMAL_R, u, ELGAMAL_P)
    x0_pre = pow(ELGAMAL_R, 20, ELGAMAL_P).to_bytes(64, "little")
    x1_pre = pow(s_elg, 20, ELGAMAL_P)

    out = bytearray()
    remaining = len(data)
    dec_start = 0

    for i in range(num_real):
        block_size = sizes[i] * BLOCK_UNIT
        n_copy = min(block_size, remaining)

        k16 = bytearray(16)
        iv16 = bytearray(16)
        for j in range(16):
            state = _sm64(state)
            k16[j] = state & 0xFF
            iv16[j] = (state >> 8) & 0xFF

        plain = data[dec_start:dec_start + n_copy]
        padded = plain + b"\x00" * (block_size - n_copy)
        cipher = aes128_ofb(bytes(k16), bytes(iv16), padded)

        key_iv = bytes(k16) + bytes(iv16)
        head = bytearray(AUTH_SIZE)
        for c in range(4):
            ct = x1_pre * int.from_bytes(key_iv[c * 8:c * 8 + 8], "little")
            head[c * 128:c * 128 + 64] = x0_pre
            head[c * 128 + 64:(c + 1) * 128] = ct.to_bytes(64, "little")
        struct.pack_into("<Q", head, 0x200, cityhash64(plain))

        for j in range(AUTH_SIZE):
            state = _sm64(state)
            head[j] ^= state & 0xFF

        out += head + cipher
        remaining -= n_copy
        dec_start += n_copy

    rands = bytearray(32)
    sa = WILDS_SEED_RSA
    for i in range(32):
        sa = (sa + SM_ADD) & MASK64
        rands[i] = sa & 0xFF
    rands[0:8] = struct.pack("<Q", inv_key)
    enc_key = pow(int.from_bytes(bytes(rands), "little"), 65537, RSA_N)
    out += enc_key.to_bytes(0x80, "little")
    return bytes(out)


def unpack_save(file_bytes: bytes, steamid64: int) -> bytes:
    """Decrypt and decompress a DSSS v2 Mandarin save file to RSZ plaintext."""
    if len(file_bytes) < 28 or file_bytes[:4] != b"DSSS":
        raise ValueError("Not a DSSS save file")
    version, flags = struct.unpack_from("<II", file_bytes, 4)
    if version != 2:
        raise ValueError(f"Unsupported save version: {version}")

    stored_hash = struct.unpack_from("<I", file_bytes, len(file_bytes) - 4)[0]
    calc_hash = murmur3_32(file_bytes[:-4], 0xFFFFFFFF)
    if stored_hash != calc_hash:
        raise ValueError("File-level Murmur3 checksum mismatch")

    if not (flags & FLAG_MANDARIN):
        raise ValueError(f"Unsupported save flags: {flags:#x}")

    offset = 16
    decrypted_len = struct.unpack_from("<Q", file_bytes, len(file_bytes) - 12)[0]
    enc = file_bytes[offset:len(file_bytes) - 4]
    payload = mandarin_decrypt(enc, decrypted_len, steamid64)

    if flags & FLAG_DEFLATE:
        _, _, comp_size, decomp_size = struct.unpack_from("<QIIQ", payload, 0)
        compressed = payload[24:24 + comp_size]
        plain = zlib.decompress(compressed, -15)
        if len(plain) != decomp_size:
            raise ValueError("Decompressed size mismatch")
        return plain
    return payload


def pack_save(plain: bytes, steamid64: int) -> bytes:
    """Compress and encrypt RSZ plaintext into a DSSS v2 Mandarin save file."""
    comp = zlib.compressobj(5, zlib.DEFLATED, -15)
    compressed = comp.compress(plain) + comp.flush()
    payload = (
        struct.pack("<QIIQ", len(compressed) + 0x10, 1, len(compressed), len(plain))
        + compressed
    )

    head = b"DSSS" + struct.pack("<II", 2, FLAG_DEFLATE | FLAG_MANDARIN) + b"\x00" * 4
    enc = mandarin_encrypt(payload, steamid64)
    body = head + enc + struct.pack("<Q", len(payload))
    pad = (-len(body)) % 4
    body += b"\x00" * pad
    return body + struct.pack("<I", murmur3_32(body, 0xFFFFFFFF))
