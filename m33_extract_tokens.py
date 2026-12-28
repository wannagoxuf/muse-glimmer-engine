# 从盘缓存文件里取出 prompt 的 token 序列，写成 JSON（只读 56 字节头 + tokens 段，不读 KV）。
# 文件格式见 tools/server/server-slot-sched.cpp：头之后紧跟 server_tokens::serialize() 的字节。
# 用法：python3 m33_extract_tokens.py <cache 文件> <输出目录>
import json
import os
import struct
import sys

src, outdir = sys.argv[1], sys.argv[2]

with open(src, "rb") as f:
    hdr = f.read(56)
    magic, version, n_tokens, n_ckpt, size_tokens, size_main, size_drft, size_ckpt = struct.unpack("<IIQQQQQQ", hdr)
    assert magic == 0x48434143 and version == 2, (hex(magic), version)
    raw = f.read(size_tokens)
    assert len(raw) == size_tokens, (len(raw), size_tokens)

assert size_tokens % 4 == 0
packed = struct.unpack("<%dI" % (size_tokens // 4), raw)
# [LLAMA_TOKEN_NULL, SERVER_TOKENS_STATE_VERSION, n_tokens, token ids..., media_keys_len]
assert packed[0] == 0xFFFFFFFF, "format marker"       # LLAMA_TOKEN_NULL
assert packed[1] == 1, "state version"                # SERVER_TOKENS_STATE_VERSION
assert packed[2] == n_tokens == len(packed) - 4, (packed[2], n_tokens, len(packed))
assert packed[3 + n_tokens] == 0, "media chunks are not expected"   # media_keys_len

tokens = list(packed[3:3 + n_tokens])
with open(os.path.join(outdir, "tokens_full.json"), "w") as f:
    json.dump(tokens, f, separators=(",", ":"))

print("file      : %s" % os.path.basename(src))
print("n_tokens  : %d" % n_tokens)
print("size_file : %.3f MiB (main %.1f + drft %.1f + ckpt %.1f)" % (
    (56 + size_tokens + size_main + size_drft + size_ckpt) / 1048576.0,
    size_main / 1048576.0, size_drft / 1048576.0, size_ckpt / 1048576.0))
print("n_checkpoints: %d" % n_ckpt)
print("first 40 : %s" % tokens[:40])
print("last 20  : %s" % tokens[-20:])
