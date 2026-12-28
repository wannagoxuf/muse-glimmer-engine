#!/usr/bin/env python3
# -*- coding: utf-8 -*-
# 全量打印 GGUF 元数据（数组只报数量）
import struct

path = "/D/home/wannago/work/models/Muse-Glimmer-1.5-30B-GGUF/Muse-Glimmer-1.5-30B-INT4-Q4_K.gguf"
TYP_SIZES = {0:1, 1:1, 2:2, 3:2, 4:4, 5:4, 6:8, 7:8, 8:0, 9:8, 10:16}
SCAL_FMT = {1:"<b", 2:"<h", 3:"<H", 4:"<i", 5:"<I", 6:"<f", 7:"<d", 9:"<Q"}

def read_str(f):
    (n,) = struct.unpack("<Q", f.read(8))
    return f.read(n).decode("utf-8", "replace")

def skip_val(f, t):
    if t == 8:
        read_str(f)
        return None
    if t == 10:
        at, n = struct.unpack("<IQ", f.read(12))
        for _ in range(n):
            skip_val(f, at)
        return "<array %d type %d>" % (n, at)
    return struct.unpack(SCAL_FMT[t], f.read(TYP_SIZES[t]))[0]

meta = {}
with open(path, "rb") as f:
    magic, ver, n_tensors, n_kv = struct.unpack("<4sIII", f.read(16))
    print("GGUF v%d tensors=%d kv=%d" % (ver, n_tensors, n_kv))
    for _ in range(n_kv):
        k = read_str(f)
        t = struct.unpack("<I", f.read(4))[0]
        meta[k] = skip_val(f, t)

for k in sorted(meta):
    v = meta[k]
    if v is None:
        continue
    print("%-64s %s" % (k, v))
