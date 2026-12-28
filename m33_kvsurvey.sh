#!/bin/bash
# 只读：KV pool 现状——生产显存实际占用、启动日志里的 KV/缓冲分配量、env.sh 现行值、运行实例的 n_ctx/n_ctx_slot/参数
set -u
P=/D/home/wannago/work/glimmer-prod
cd "$P"

echo "=== GPU 显存现状 ==="
nvidia-smi --query-gpu=index,memory.used,memory.total --format=csv,noheader
echo "进程分配量（cuda 段）:"
pid=$(cat glimmer.pid)
nvidia-smi --query-compute-apps=pid,used_memory --format=csv,noheader | head -8

echo
echo "=== 本次启动日志里的显存分配（KV / compute buffer / 权重）==="
start=$(command grep -an "llama_server: initializing" logs/glimmer-server.log | tail -1 | cut -d: -f1)
tail -n +"$start" logs/glimmer-server.log | command grep -aiE "kv.?cache|compute|buffer|mem_required|weights|mem lock|CUDA0|CUDA1|n_ctx|kv_unified|kv cell|iswa|swa" | cut -c1-230 | head -45

echo
echo "=== env.sh 现行相关值 ==="
command grep -E "GLIMMER_CTX|GLIMMER_NP|GLIMMER_KV|GLIMMER_CTK|GLIMMER_CTV|CACHE_RAM|UNIFIED|PER_SLOT" env.sh

echo
echo "=== 运行实例实际参数（/props 摘要）==="
curl -s --max-time 5 127.0.0.1:12347/props | python3 -c '
import json,sys
j=json.load(sys.stdin)
d=j.get("default_generation_settings",{})
print("model alias:", j.get("model_alias"))
print("total_ctx :", j.get("model_ctx_size") or d.get("n_ctx"))
print("n_ctx_seq :", d.get("n_ctx_seq"))
print("n_slots   :", d.get("n_slots"))
print("params n_ctx:", j.get("params",{}).get("n_ctx"))
print("kv_unified:", j.get("params",{}).get("kv_unified"))
print("swa_full  :", j.get("params",{}).get("swa_full"))
print("ctk/ctv   :", j.get("params",{}).get("cache_type_k"), j.get("params",{}).get("cache_type_v"))
' 2>&1
curl -s --max-time 5 127.0.0.1:12347/metrics | command grep -E "^(llamacpp:kv_cache_tokens|llamacpp:kv_cache_cells|llamacpp:n_ctx|llamacpp:n_slot|llamacpp:kv)" | head
echo
echo "=== /slots 单槽容量 ==="
curl -s --max-time 5 127.0.0.1:12347/slots | python3 -c '
import json,sys
s=json.load(sys.stdin)
for x in s[:2]:
    print({k:x.get(k) for k in ("id","n_ctx","n_ctx_slot","is_processing","prompt") if k in x} if isinstance(x,dict) else x)
' 2>&1 | head -6
