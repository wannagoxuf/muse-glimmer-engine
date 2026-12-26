# -*- coding: utf-8 -*-
"""落盘修复补丁 v2b：头文件的类构造签名 + compat_legacy 成员。"""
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

patch("tools/server/server-slot-sched.h", [
    (
"""    // compat: 16 hex chars, changes when the saved states can no longer be used (other model, mmproj, etc.)
    // limit_size: in bytes, 0 = no limit
    server_prompt_cache_disk(const std::string & dir, const std::string & compat, size_t limit_size, bool has_mtmd);""",
"""    // compat: 16 hex chars, changes when the saved states can no longer be used (other model, mmproj, etc.)
    // compat_legacy: the pre-12-26 signature, files with this prefix are read too (see compat_add_file_impl)
    // limit_size: in bytes, 0 = no limit
    server_prompt_cache_disk(const std::string & dir, const std::string & compat, const std::string & compat_legacy,
            size_t limit_size, bool has_mtmd);""",
    ),
    (
"""    std::filesystem::path dir;
    std::string compat;
    size_t limit_size;
    bool has_mtmd;""",
"""    std::filesystem::path dir;
    std::string compat;
    std::string compat_legacy; // the pre-12-26 signature, files with this prefix are read too
    size_t limit_size;
    bool has_mtmd;""",
    ),
])

print("ALL OK")
