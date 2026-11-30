"""Extracts named files from Dragon's Dogma 2 .pak archives (logic follows Ekey/REE.PAK.Tool).

usage: pakget.py <game dir> <out dir> <path> [<path> ...]
Paths are like natives/STM/Movie/mv/mv7011/mv7011.mov.1.X64. Later patch archives win.
"""
import glob
import os
import struct
import sys

import zstandard
import zlib

MODULUS = bytes([
    0x7D, 0x0B, 0xF8, 0xC1, 0x7C, 0x23, 0xFD, 0x3B, 0xD4, 0x75, 0x16, 0xD2, 0x33, 0x21, 0xD8, 0x10,
    0x71, 0xF9, 0x7C, 0xD1, 0x34, 0x93, 0xBA, 0x77, 0x26, 0xFC, 0xAB, 0x2C, 0xEE, 0xDA, 0xD9, 0x1C,
    0x89, 0xE7, 0x29, 0x7B, 0xDD, 0x8A, 0xAE, 0x50, 0x39, 0xB6, 0x01, 0x6D, 0x21, 0x89, 0x5D, 0xA5,
    0xA1, 0x3E, 0xA2, 0xC0, 0x8C, 0x93, 0x13, 0x36, 0x65, 0xEB, 0xE8, 0xDF, 0x06, 0x17, 0x67, 0x96,
    0x06, 0x2B, 0xAC, 0x23, 0xED, 0x8C, 0xB7, 0x8B, 0x90, 0xAD, 0xEA, 0x71, 0xC4, 0x40, 0x44, 0x9D,
    0x1C, 0x7B, 0xBA, 0xC4, 0xB6, 0x2D, 0xD6, 0xD2, 0x4B, 0x62, 0xD6, 0x26, 0xFC, 0x74, 0x20, 0x07,
    0xEC, 0xE3, 0x59, 0x9A, 0xE6, 0xAF, 0xB9, 0xA8, 0x35, 0x8B, 0xE0, 0xE8, 0xD3, 0xCD, 0x45, 0x65,
    0xB0, 0x91, 0xC4, 0x95, 0x1B, 0xF3, 0x23, 0x1E, 0xC6, 0x71, 0xCF, 0x3E, 0x35, 0x2D, 0x6B, 0xE3, 0x00])

RES_MODULUS = bytes([
    0x13, 0xD7, 0x9C, 0x89, 0x88, 0x91, 0x48, 0x10, 0xD7, 0xAA, 0x78, 0xAE, 0xF8, 0x59, 0xDF, 0x7D,
    0x3C, 0x43, 0xA0, 0xD0, 0xBB, 0x36, 0x77, 0xB5, 0xF0, 0x5C, 0x02, 0xAF, 0x65, 0xD8, 0x77, 0x03, 0x00])
RES_EXPONENT = bytes([
    0xC0, 0xC2, 0x77, 0x1F, 0x5B, 0x34, 0x6A, 0x01, 0xC7, 0xD4, 0xD7, 0x85, 0x2E, 0x42, 0x2B, 0x3B,
    0x16, 0x3A, 0x17, 0x13, 0x16, 0xEA, 0x83, 0x30, 0x30, 0xDF, 0x3F, 0xF4, 0x25, 0x93, 0x20, 0x01, 0x00])

le = lambda b: int.from_bytes(b, "little", signed=True)


def to_bytes(n):
    length = max(1, (n.bit_length() + 8) // 8)
    return n.to_bytes(length, "little", signed=True)


def murmur3(data, seed=0xFFFFFFFF):
    c1, c2, h = 0xCC9E2D51, 0x1B873593, seed
    rotl = lambda x, r: ((x << r) | (x >> (32 - r))) & 0xFFFFFFFF
    n = len(data) // 4
    for i in range(n):
        k = struct.unpack_from("<I", data, i * 4)[0]
        k = rotl((k * c1) & 0xFFFFFFFF, 15) * c2 & 0xFFFFFFFF
        h = (rotl(h ^ k, 13) * 5 + 0xE6546B64) & 0xFFFFFFFF
    tail, k = data[n * 4:], 0
    for i, b in enumerate(tail):
        k |= b << (8 * i)
    if tail:
        k = rotl((k * c1) & 0xFFFFFFFF, 15) * c2 & 0xFFFFFFFF
        h ^= k
    h ^= len(data)
    h ^= h >> 16; h = h * 0x85EBCA6B & 0xFFFFFFFF
    h ^= h >> 13; h = h * 0xC2B2AE35 & 0xFFFFFFFF
    h ^= h >> 16
    return h


def name_hash(path):
    lower = murmur3(path.lower().encode("utf-16-le"))
    upper = murmur3(path.upper().encode("utf-16-le"))
    return (upper << 32) | lower


def read_map_table(f, entry_size):
    if entry_size == 8:
        _max_block, count = struct.unpack("<ii", f.read(8))
    else:
        count, _max_block = struct.unpack("<ii", f.read(8))
    table = []
    for _ in range(count):
        offset, size = struct.unpack("<II", f.read(8))
        if entry_size == 16:
            f.read(8)
        table.append((offset + ((size & 0x3FF) << 32), size >> 10))
    return table


def decrypt_resource(buf):
    size = struct.unpack_from("<q", buf, 0)[0]
    out = bytearray(size + 1)
    mod, exp = le(RES_MODULUS), le(RES_EXPONENT)
    for i in range((len(buf) - 8) // 128):
        key = le(buf[8 + i * 128: 8 + i * 128 + 64])
        data = le(buf[8 + i * 128 + 64: 8 + i * 128 + 128])
        block = to_bytes(data // pow(key, exp, mod))
        out[i * 8: i * 8 + len(block)] = block
    return bytes(out[:size])


def open_pak(path):
    f = open(path, "rb")
    magic, major, minor, feature, total, _fp = struct.unpack("<IBBhiI", f.read(16))
    assert magic == 0x414B504B, path
    entry_size = 48 if major == 4 else 24
    table = bytearray(f.read(total * entry_size))
    chunks = []
    if feature in (8, 12, 24, 40, 44, 104):
        if feature == 24:
            f.read(4)
        elif feature in (12, 44):
            f.read(9)
        if feature == 104:
            read_map_table(f, 16)
        enc_key = f.read(128) + b"\x00"
        key = to_bytes(pow(le(enc_key), 0x10001, le(MODULUS)))
        for i in range(len(table)):
            table[i] ^= (i + key[i % 32] * key[i % 29]) & 0xFF
        if feature in (40, 44, 104):
            chunks = read_map_table(f, 8)
    elif feature != 0:
        raise ValueError(f"{path}: unsupported feature {feature}")
    entries = {}
    for i in range(total):
        lo, hi, offset, csize, dsize, attr, _crc = struct.unpack_from("<IIqqqqQ", table, i * 48)
        entries[(hi << 32) | lo] = (offset, csize, dsize, attr)
    return f, feature, entries, chunks


def read_entry(f, feature, chunks, entry):
    offset, csize, dsize, attr = entry
    compression, encryption = attr & 0xF, (attr >> 16) & 0xFF
    if compression == 0 and feature in (40, 44, 104) and attr in (0x1000000, 0x1000400, 0x1000800, 0x1000C00):
        out, remain, chunk_id = bytearray(), csize, offset
        while remain > 0:
            c_off, c_size = chunks[chunk_id]
            f.seek(c_off)
            raw = f.read(c_size)
            out += raw if c_size == 524288 else zstandard.ZstdDecompressor().decompress(raw, max_output_size=1 << 20)
            chunk_id += 1
            remain -= c_size
        return bytes(out[:dsize])
    f.seek(offset)
    raw = f.read(csize)
    if compression == 0:
        return raw
    if encryption:
        raw = decrypt_resource(raw)
    if compression == 1:
        return zlib.decompress(raw, -15)
    if compression == 2:
        return zstandard.ZstdDecompressor().decompress(raw, max_output_size=max(dsize, 1))
    raise ValueError(f"unknown compression {compression} (attr {attr:#x})")


def main():
    game, out_dir, paths = sys.argv[1], sys.argv[2], sys.argv[3:]
    paks = sorted(glob.glob(os.path.join(game, "re_chunk_000.pak*")), key=lambda p: (len(p), p))
    opened = []
    for pak in paks:
        f, feature, entries, chunks = open_pak(pak)
        print(f"{os.path.basename(pak)}: feature {feature}, {len(entries)} entries, {len(chunks)} chunks")
        opened.append((pak, f, feature, entries, chunks))
    for path in paths:
        h = name_hash(path)
        found = None
        for pak, f, feature, entries, chunks in opened:
            if h in entries:
                found = (pak, f, feature, chunks, entries[h])
        if found is None:
            print(f"{path}: not found")
            continue
        pak, f, feature, chunks, entry = found
        data = read_entry(f, feature, chunks, entry)
        target = os.path.join(out_dir, path.replace("/", os.sep))
        os.makedirs(os.path.dirname(target), exist_ok=True)
        open(target, "wb").write(data)
        print(f"{path}: {len(data)} bytes from {os.path.basename(pak)}, attr {entry[3]:#x}, head {data[:16].hex()}")


if __name__ == "__main__":
    main()
