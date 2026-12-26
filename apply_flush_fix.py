# -*- coding: utf-8 -*-
"""落盘修复补丁（12-26 主人令「落盘的问题要修」）：
1. compat 签名去路径化：盘缓存按 basename+size+mtime 识别，换启动路径/换 prod 根不再作废
   （顺带让 12-26 换路径时作废的 f40d 系列 ~17GB 旧缓存复活——文件名/大小/mtime 都没变）。
2. 停机 flush 全量可观测：每个 slot 的 prompt_save 结果、每个 state 的落盘结果、汇总行——
   再也不允许「谁没存上」静默。
3. flush_prompt_cache 存全部 slot（含循环退出后仍标 processing 的）——停机时池数据完好，
   丢它就是全量重算。
"""
import io

ROOT = "/D/home/wannago/work/glimmer-turbo-tp2-m22/llama.cpp/"

def patch(path, subs):
    p = ROOT + path
    s = io.open(p, encoding="utf-8").read()
    for i, (old, new) in enumerate(subs):
        assert s.count(old) == 1, "anchor %d in %s: count=%d\n---\n%s" % (i, path, s.count(old), old[:200])
        s = s.replace(old, new)
    io.open(p, "w", encoding="utf-8", newline="\n").write(s)
    print("patched %-42s (%d subs)" % (path, len(subs)))

# -------------------------------------------------- 1) 签名去路径化
patch("tools/server/server-slot-sched.cpp", [
    (
"""// a file is known by its path, size and time, reading a model to hash it takes too long
static void compat_add_file(std::string & buf, const std::string & path) {
    std::error_code ec;
    compat_add(buf, path);
    compat_add(buf, (uint64_t) (path.empty() ? 0 : fs::file_size(path, ec)));
    compat_add(buf, (int64_t)  (path.empty() ? 0 : fs::last_write_time(path, ec).time_since_epoch().count()));
}""",
"""// a file is known by its name, size and time, reading a model to hash it takes too long.
// the directory prefix is deliberately left out: reaching the same files through another path
// (a moved models directory, a symlinked prod root) must not invalidate the on-disk cache.
static void compat_add_file(std::string & buf, const std::string & path) {
    std::error_code ec;
    compat_add(buf, path.empty() ? std::string() : fs::path(path).filename().string());
    compat_add(buf, (uint64_t) (path.empty() ? 0 : fs::file_size(path, ec)));
    compat_add(buf, (int64_t)  (path.empty() ? 0 : fs::last_write_time(path, ec).time_since_epoch().count()));
}""",
    ),
    # -------------------------------------------------- 2a) save_to_disk 返回 bool
    (
"""void server_prompt_cache::save_to_disk(const server_prompt_cache_state & state) {
    if (disk) {
        disk->save(state);
    }
}

void server_prompt_cache::flush_to_disk() {
    for (const auto & state : states) {
        save_to_disk(state);
    }
}""",
"""bool server_prompt_cache::save_to_disk(const server_prompt_cache_state & state) {
    return disk && disk->save(state);
}

// [flush-report] shutdown must never silently drop a state: every entry is accounted for in the log,
// a lost archive means a full recompute of its session on the next start.
void server_prompt_cache::flush_to_disk() {
    size_t n_saved = 0;
    size_t n_tokens = 0;

    for (const auto & state : states) {
        if (state.prompt.tokens.empty()) {
            SRV_WRN(" - flush: empty state, skipping (data.main = %.3f MiB)\\n", state.data.main.size() / (1024.0 * 1024.0));
            continue;
        }
        if (save_to_disk(state)) {
            n_saved++;
            n_tokens += state.prompt.tokens.size();
        } else {
            SRV_WRN(" - flush: state with %zu tokens was NOT saved to disk\\n", state.prompt.tokens.size());
        }
    }

    SRV_INF("flush: %zu/%zu prompt states (%zu tokens) are on disk\\n", n_saved, states.size(), n_tokens);

    return n_saved == states.size();
}""",
    ),
])

# -------------------------------------------------- 2b) 头文件声明
patch("tools/server/server-slot-sched.h", [
    (
"""    void flush_to_disk();""",
"""    bool flush_to_disk();   // returns true when every state is on disk (see the flush log lines)""",
    ),
    (
"""    void save_to_disk(const server_prompt_cache_state & state);""",
"""    bool save_to_disk(const server_prompt_cache_state & state);""",
    ),
])

# -------------------------------------------------- 3) flush_prompt_cache 全量 + 每槽日志
patch("tools/server/server-context.cpp", [
    (
"""    // keeps the prompts for the next start, the idle slots included
    void flush_prompt_cache() {
        if (!prompt_cache || !prompt_cache->disk) {
            return;
        }

        for (auto & slot : slots) {
            if (!slot.is_processing()) {
                slot.prompt_save(*prompt_cache);
            }
        }

        prompt_cache->flush_to_disk();
    }""",
"""    // keeps the prompts for the next start: every slot is flushed, the idle ones and the ones still
    // marked processing alike (by the time this runs the loop is stopped and the pool data is intact
    // - dropping a slot here means a full recompute of its session on the next start)
    void flush_prompt_cache() {
        if (!prompt_cache || !prompt_cache->disk) {
            return;
        }

        for (auto & slot : slots) {
            if (slot.prompt.tokens.empty()) {
                continue;
            }
            const bool saved = slot.prompt_save(*prompt_cache);
            SLT_INF(slot, "flush: %d prompt tokens -> %s\\n", (int) slot.prompt.tokens.size(), saved ? "cached" : "NOT cached");
        }

        prompt_cache->flush_to_disk();
    }""",
    ),
])

print("ALL OK")
