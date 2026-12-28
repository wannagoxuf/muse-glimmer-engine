# -*- coding: utf-8 -*-
# 受控实验：请求是缓存条目的前缀（缓存比请求长）。用法：python3 -u m33_run_prefix.py <tag> <N1> [N2 ...]
#   对每个 N 发一次 prompt = tokens[:N] 的 /completion，打印耗时与 prompt_n（prompt_n≈N 即全量重算）
import json
import sys
import time
import urllib.request

BASE = "http://127.0.0.1:12351"
TDIR = "/D/home/wannago/work/tmp-m33"

tag = sys.argv[1]
nums = [int(x) for x in sys.argv[2:]]
tokens = json.load(open("%s/tokens_full.json" % TDIR))
print("tokens_full: %d  请求长度: %s" % (len(tokens), nums))

for n in nums:
    body = {"prompt": tokens[:n], "n_predict": 4, "temperature": 0.0, "cache_prompt": True, "stream": False}
    req = urllib.request.Request(BASE + "/completion", data=json.dumps(body).encode("utf-8"),
                                 headers={"Content-Type": "application/json"})
    t0 = time.time()
    with urllib.request.urlopen(req, timeout=900) as r:
        res = json.loads(r.read().decode("utf-8"))
    t = res.get("timings", {})
    print("[N=%d] wall=%.3fs prompt_n=%s prompt_ms=%s  -> %s" % (
        n, time.time() - t0, t.get("prompt_n"), t.get("prompt_ms"),
        "全量重算" if int(t.get("prompt_n", 0)) > n // 2 else "复用"))
    time.sleep(3)

print("DONE tag=%s" % tag)
