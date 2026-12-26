# -*- coding: utf-8 -*-
"""M31 取证探针：GLIMMER_GAP_PROBE=1 时，server 批循环三段（render/decode/post_decode）逐批计时，
>50ms 的段打明细；post_decode 里的采样调用前后计时。定位 prefill 空洞与 decode 步的 CPU 段成分。"""
import io

ROOT = "/D/home/wannago/work/glimmer-turbo-tp2-m22/llama.cpp/"

def patch(path, subs):
    p = ROOT + path
    s = io.open(p, encoding="utf-8").read()
    for i, (old, new) in enumerate(subs):
        assert s.count(old) == 1, "anchor %d in %s: count=%d\n---\n%s" % (i, path, s.count(old), old[:200])
        s = s.replace(old, new)
    io.open(p, "w", encoding="utf-8", newline="\n").write(s)
    print("patched %s (%d subs)" % (path, len(subs)))

# -------------------------------------------------- 批循环三段计时
patch("tools/server/server-context.cpp", [
    (
"""        int32_t off_next = 0;
        int32_t n_batch = llama_n_batch(ctx_tgt);
        for (int32_t off = 0; off < batch.size(); off = off_next) {
            const int32_t n_tokens = std::min(n_batch, batch.size() - off);
            try {
                scoped_timer t(t_decode, n_decode);
                // TODO @ngxson : maybe handle n_batch == 1 here instead of inside decode()

                ggml_lprof_since("3_loop");
                batch.render(off, n_tokens);
                bool ok = decode(n_batch, off);""",
"""        int32_t off_next = 0;
        int32_t n_batch = llama_n_batch(ctx_tgt);
        // [gap-probe] per-batch breakdown of render/decode/post_decode, GLIMMER_GAP_PROBE=1
        static const int g_gap_probe = getenv("GLIMMER_GAP_PROBE") ? atoi(getenv("GLIMMER_GAP_PROBE")) : 0;
        for (int32_t off = 0; off < batch.size(); off = off_next) {
            const int32_t n_tokens = std::min(n_batch, batch.size() - off);
            const int64_t t_gap0 = g_gap_probe ? ggml_time_us() : 0;
            try {
                scoped_timer t(t_decode, n_decode);
                // TODO @ngxson : maybe handle n_batch == 1 here instead of inside decode()

                ggml_lprof_since("3_loop");
                batch.render(off, n_tokens);
                const int64_t t_gap1 = g_gap_probe ? ggml_time_us() : 0;
                bool ok = decode(n_batch, off);
                const int64_t t_gap2 = g_gap_probe ? ggml_time_us() : 0;""",
    ),
    (
"""            try {
                scoped_timer t(t_post_decode, n_post_decode);
                ggml_lprof_scope lp("srv", "4_post_decode(all)");
                post_decode(n_tokens, off);
            } catch (const std::exception & e) {
                SRV_ERR("post_decode() failed: %s\\n", e.what());
                abort_all_slots("post_decode() failed: " + std::string(e.what()));
                break; // stop any further processing
            }
        }
    }""",
"""            try {
                scoped_timer t(t_post_decode, n_post_decode);
                ggml_lprof_scope lp("srv", "4_post_decode(all)");
                post_decode(n_tokens, off);
            } catch (const std::exception & e) {
                SRV_ERR("post_decode() failed: %s\\n", e.what());
                abort_all_slots("post_decode() failed: " + std::string(e.what()));
                break; // stop any further processing
            }
            if (g_gap_probe) {
                const int64_t t_gap3 = ggml_time_us();
                if (t_gap3 - t_gap0 > 50000) {
                    fprintf(stderr, "[gap] off=%d n=%d render=%.1f decode=%.1f post=%.1f total=%.1f ms\\n",
                            off, n_tokens, (t_gap1 - t_gap0)/1e3, (t_gap2 - t_gap1)/1e3, (t_gap3 - t_gap2)/1e3, (t_gap3 - t_gap0)/1e3);
                }
            }
        }
    }""",
    ),
])

print("ALL OK")
