# -*- coding: utf-8 -*-
# M33/M34 端到端测试驱动（在 gpu4090 上跑，对着测试实例 12351）。用法：python3 -u m33_run_test.py <tag> [K]
#   R1  把缓存里的整段 token 原样发 /completion          期望：盘恢复（不重算），槽里留下 58 万 token 残留
#   R2  异源短请求 = 缓存开头 K 个 token + 另一句话        期望：守卫开=不借带残留的槽；守卫关=借槽并触发归档
#   R3  同源续算 = 缓存整段 token + 一句新话               期望：仍借原槽走 RAM 缓存增量，不被守卫误伤
#   R4  chat 接口冒烟                                      期望：回答正常
# 每步打印墙钟耗时与响应里的 timings；调度行为看实例日志（外层 grep）。
import json
import sys
import time
import urllib.request

BASE = "http://127.0.0.1:12351"
TDIR = "/D/home/wannago/work/tmp-m33"
ALIEN_A = " The weather forecast for tomorrow says it will be sunny with a light breeze in the afternoon."
ALIEN_B = "\n\nIn one short sentence, what is the main topic of the text above?"

tag = sys.argv[1]
K = int(sys.argv[2]) if len(sys.argv) > 2 else 30


def post(path, body, timeout=900):
    req = urllib.request.Request(BASE + path, data=json.dumps(body).encode("utf-8"),
                                 headers={"Content-Type": "application/json"})
    t0 = time.time()
    with urllib.request.urlopen(req, timeout=timeout) as r:
        data = r.read()
    return time.time() - t0, json.loads(data.decode("utf-8"))


def show(name, wall, res):
    t = res.get("timings", {})
    extra = {k: res[k] for k in ("prompt_n", "cached_n", "n_past", "n_keep", "slot_id", "stop_reason", "truncated") if k in res}
    content = (res.get("content") or "").replace("\n", "\\n")
    print("[%s] wall=%.3fs prompt_n=%s prompt_ms=%s predicted_n=%s predicted_ms=%s prompt_tok/s=%s %s" % (
        name, wall, t.get("prompt_n"), t.get("prompt_ms"), t.get("predicted_n"), t.get("predicted_ms"),
        t.get("prompt_per_second"), extra if extra else ""))
    print("      content[:300] = %s" % content[:300])
    for k in ("tokens_evaluated", "probs", "completion_probabilities"):
        res.pop(k, None)
    rest = {k: v for k, v in res.items() if k not in ("content", "timings", "model", "system_info", "prompt")}
    if rest:
        print("      rest = %s" % json.dumps(rest, ensure_ascii=False)[:400])
    return t


tokens = json.load(open("%s/tokens_full.json" % TDIR))
print("tokens_full: %d" % len(tokens))

_, ta = post("/tokenize", {"content": ALIEN_A, "add_special": False})
_, tb = post("/tokenize", {"content": ALIEN_B, "add_special": False})
alien_a, alien_b = ta["tokens"], tb["tokens"]
print("alien_a: %d tokens %s" % (len(alien_a), alien_a[:12]))
print("alien_b: %d tokens %s" % (len(alien_b), alien_b[:12]))
while K < 200 and alien_a[0] == tokens[K]:
    K += 1
print("K = %d (tokens[K] = %d, alien_a[0] = %d)" % (K, tokens[K], alien_a[0]))

base = {"n_predict": 16, "temperature": 0.0, "cache_prompt": True, "stream": False}

print("\n=== R1 整段缓存 token 原样发（期望盘恢复） ===")
w, r = post("/completion", dict(base, prompt=tokens, n_predict=8))
t1 = show("R1", w, r)
assert t1.get("prompt_n", 0) < 2000, "R1 prompt_n=%s：疑似全量重算" % t1.get("prompt_n")

time.sleep(3)
print("\n=== R2 异源短请求（缓存开头 %d token + 另一句话，共 %d token）===" % (K, K + len(alien_a)))
w, r = post("/completion", dict(base, prompt=tokens[:K] + alien_a, n_predict=16))
show("R2", w, r)

time.sleep(3)
print("\n=== R3 同源续算（缓存整段 + 一句新话） ===")
w, r = post("/completion", dict(base, prompt=tokens + alien_b, n_predict=32))
t3 = show("R3", w, r)
assert t3.get("prompt_n", 0) < 2000, "R3 prompt_n=%s：疑似全量重算" % t3.get("prompt_n")

time.sleep(2)
print("\n=== R4 chat 冒烟 ===")
w, r = post("/v1/chat/completions", {
    "messages": [{"role": "user", "content": "用一句话说明什么是投机解码（speculative decoding）。"}],
    "temperature": 0.0, "max_tokens": 120})
msg = r["choices"][0]["message"]
print("[R4] wall=%.3fs finish=%s usage=%s" % (w, r["choices"][0].get("finish_reason"), r.get("usage")))
print("      content = %s" % (msg.get("content") or "").replace("\n", "\\n")[:400])
if msg.get("reasoning_content"):
    print("      reasoning[:200] = %s" % msg["reasoning_content"].replace("\n", "\\n")[:200])

print("\nDONE tag=%s" % tag)
